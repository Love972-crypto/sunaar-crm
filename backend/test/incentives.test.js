// ============================================================================
// CRM incentive + Conversion report CSV (20-Dec-2026) — tests.
// ============================================================================
// Part 1 (no database): the owner's rules exactly as given —
//   • a bill = a CUSTOMER (showroom code + Customer ID), counted once, for all time, first entry wins;
//   • split bills within a day or two are added together; ₹15,00,000 → 2 bills, ₹25,00,000 → 3;
//   • the month's bill count picks ONE slab rate for all the bills (0–24 ₹50 · 25–49 ₹75 ·
//     50–99 ₹100 · 100+ ₹125);
//   • Kitty earns nothing;
//   • the Conversion report CSV has the old site's 23 columns, one line per kitty / invoice.
// Part 2 (real app + database, RLS roles active): the API — who may read, who may change the
// rules, that a saved rule changes the result, that another company sees nothing.
//
// Part 2 SELF-SKIPS until db/migrate-lead-conversions.sql has run. Only `zzin-` rows are created.

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const {
  DEFAULT_RULES, validateRules, rulesFromSettings, slabRate, billsForValue, uniqueId, uniqueId2,
  classifyEntries, summarizeMonth, CONVERSION_CSV_HEADERS, buildConversionCsv,
} = require('../src/services/incentives');

const RULES = rulesFromSettings(null);

let seq = 0;
// One purchase entry. `at` is the ENTRY order (minutes), not the bill date.
function entry(over = {}) {
  seq += 1;
  return {
    id: `e${String(seq).padStart(4, '0')}`,
    agent_id: 'riya', agent_name: 'Riya', emp_code: 'E1',
    showroom_code: 'CHK', store_customer_id: '001', customer_mobile: '9220595959',
    purchase_amount: 50000, bill_date: '2026-01-12',
    created_at: new Date(Date.UTC(2026, 0, 12, 10, seq)).toISOString(),
    ...over,
  };
}
const statusOf = (list) => list.map((e) => `${e.id.slice(-1)}:${e.status}:${e.counted_bills}`);

describe('incentive rules — defaults and validation', () => {
  it('defaults are the owner\'s numbers', () => {
    assert.deepEqual(DEFAULT_RULES.slabs.map((s) => [s.from, s.rate]), [[0, 50], [25, 75], [50, 100], [100, 125]]);
    // 23-Dec-2026: the owner added a fourth step — ₹50,00,000 and above counts as 4 bills.
    assert.deepEqual(DEFAULT_RULES.big_bill_tiers.map((t) => [t.amount, t.bills]),
      [[1500000, 2], [2500000, 3], [5000000, 4]]);
    assert.deepEqual(DEFAULT_RULES.call_rule, { enabled: true, max_days: 0 });
    assert.equal(DEFAULT_RULES.min_bill_amount, 0);
    assert.equal(DEFAULT_RULES.month_rule_from, '2027-01');
    assert.equal(RULES.is_default, true);
  });

  it('the new knobs: start month, call condition, minimum bill — kept when valid, refused when not', () => {
    const base = { slabs: [{ from: 0, rate: 50 }], big_bill_tiers: [] };
    const old = validateRules(base).rules;
    // A rule set saved before these existed still loads, with the defaults filled in.
    assert.deepEqual([old.month_rule_from, old.call_rule, old.min_bill_amount],
      ['2027-01', { enabled: true, max_days: 0 }, 0]);
    const r = validateRules({
      ...base, month_rule_from: '2026-12', call_rule: { enabled: false, max_days: 30 }, min_bill_amount: 999.999,
    }).rules;
    assert.deepEqual([r.month_rule_from, r.call_rule, r.min_bill_amount], ['2026-12', { enabled: false, max_days: 30 }, 1000]);
    assert.equal(validateRules({ ...base, month_rule_from: null }).rules.month_rule_from, null, 'null = the old rule for everybody');
    assert.equal(validateRules({ ...base, month_rule_from: '' }).rules.month_rule_from, null);
    const bad = (extra, why) => assert.equal(validateRules({ ...base, ...extra }).error, why);
    bad({ month_rule_from: '2026-13' }, 'invalid_month_rule_from');
    bad({ month_rule_from: 'Jan' }, 'invalid_month_rule_from');
    bad({ call_rule: { enabled: 'yes' } }, 'invalid_call_rule');
    bad({ call_rule: { enabled: true, max_days: -1 } }, 'invalid_call_rule_days');
    bad({ call_rule: { enabled: true, max_days: 1.5 } }, 'invalid_call_rule_days');
    bad({ min_bill_amount: -5 }, 'invalid_min_bill_amount');
  });

  it('nothing saved, or something broken saved → the defaults', () => {
    assert.equal(rulesFromSettings({}).is_default, true);
    assert.equal(rulesFromSettings({ incentive_rules: { slabs: [] } }).is_default, true);
    assert.equal(rulesFromSettings({ incentive_rules: 'x' }).is_default, true);
  });

  it('a saved rule set is used, sorted', () => {
    const r = rulesFromSettings({ incentive_rules: {
      slabs: [{ from: 10, rate: 80 }, { from: 0, rate: 40 }],
      big_bill_tiers: [{ amount: 3000000, bills: 4 }, { amount: 1000000, bills: 2 }],
    } });
    assert.equal(r.is_default, false);
    assert.deepEqual(r.slabs, [{ from: 0, rate: 40 }, { from: 10, rate: 80 }]);
    assert.deepEqual(r.big_bill_tiers, [{ amount: 1000000, bills: 2 }, { amount: 3000000, bills: 4 }]);
    assert.equal(r.split_window_days, 2);
  });

  it('refuses rule sets that make no sense', () => {
    const ok = { slabs: [{ from: 0, rate: 50 }], big_bill_tiers: [] };
    assert.ok(validateRules(ok).rules, 'no big-bill tier at all is allowed');
    const bad = (patch, why) => assert.equal(validateRules({ ...ok, ...patch }).error, why);
    bad({ slabs: [{ from: 5, rate: 50 }] }, 'first_slab_must_start_at_zero');
    bad({ slabs: [{ from: 0, rate: 50 }, { from: 0, rate: 60 }] }, 'duplicate_slab_from');
    bad({ slabs: [{ from: 0, rate: -1 }] }, 'invalid_slab_rate');
    bad({ slabs: [] }, 'invalid_slabs');
    bad({ big_bill_tiers: [{ amount: 0, bills: 2 }] }, 'invalid_big_bill_amount');
    bad({ big_bill_tiers: [{ amount: 100, bills: 1 }] }, 'invalid_big_bill_count');
    bad({ big_bill_tiers: [{ amount: 100, bills: 2.5 }] }, 'invalid_big_bill_count');
    bad({ big_bill_tiers: [{ amount: 100, bills: 2 }, { amount: 100, bills: 3 }] }, 'duplicate_big_bill_amount');
    // A bigger bill must not count for fewer bills than a smaller one.
    bad({ big_bill_tiers: [{ amount: 100, bills: 3 }, { amount: 200, bills: 2 }] }, 'big_bill_count_must_increase');
    bad({ split_window_days: 30 }, 'invalid_split_window_days');
    assert.equal(validateRules(null).error, 'rules_required');
  });
});

describe('slab rate — one rate for all the month\'s bills', () => {
  it('0–24 ₹50 · 25–49 ₹75 · 50–99 ₹100 · 100+ ₹125', () => {
    const at = (n) => slabRate(RULES, n);
    assert.deepEqual([0, 1, 24].map(at), [50, 50, 50]);
    assert.deepEqual([25, 49].map(at), [75, 75]);
    assert.deepEqual([50, 60, 99].map(at), [100, 100, 100]);
    assert.deepEqual([100, 500].map(at), [125, 125]);
  });
});

describe('big bill — value to bill count', () => {
  it('below ₹15,00,000 → 1; from ₹15,00,000 → 2; from ₹25,00,000 → 3', () => {
    const b = (v) => billsForValue(RULES, v);
    assert.deepEqual([0, 50000, 1499999.99].map(b), [1, 1, 1]);
    assert.deepEqual([1500000, 2499999.99].map(b), [2, 2]);
    assert.deepEqual([2500000, 4999999.99].map(b), [3, 3]);
    // 23-Dec-2026: from ₹50,00,000 → 4.
    assert.deepEqual([5000000, 90000000].map(b), [4, 4]);
  });
});

describe('unique IDs', () => {
  it('ID 1 = showroom code + Customer ID, ignoring case and spaces', () => {
    assert.equal(uniqueId({ showroom_code: 'chk', store_customer_id: ' 001 ' }), 'CHK-001');
    assert.equal(uniqueId({ showroom_code: 'CHK', store_customer_id: '0 01' }), 'CHK-001');
  });
  it('ID 2 adds the bill date and the mobile', () => {
    assert.equal(uniqueId2({
      showroom_code: 'chk', store_customer_id: '001', bill_date: '2026-01-12', customer_mobile: '9220595959',
    }), 'CHK-001-12Jan2026-9220595959');
  });
});

describe('classifyEntries — duplicates, split bills, big bills', () => {
  it('the first entry of a customer counts; a later visit is a duplicate — for all time', () => {
    const rows = [
      entry({ bill_date: '2026-01-05' }),
      entry({ bill_date: '2026-01-20' }), // same customer, 15 days later
      entry({ bill_date: '2026-06-02' }), // …and months later
    ];
    assert.deepEqual(statusOf(classifyEntries(rows, RULES)).map((s) => s.slice(2)),
      ['counted:1', 'duplicate:0', 'duplicate:0']);
  });

  it('a different Customer ID, or the same ID at another showroom, is another customer', () => {
    const out = classifyEntries([
      entry(), entry({ store_customer_id: '002' }), entry({ showroom_code: 'LDH' }),
    ], RULES);
    assert.deepEqual(out.map((e) => e.status), ['counted', 'counted', 'counted']);
  });

  it('"first" is the first ENTERED, even if a later entry has an older bill date', () => {
    const out = classifyEntries([
      entry({ agent_id: 'riya', bill_date: '2026-02-10' }),
      entry({ agent_id: 'karan', bill_date: '2026-01-03' }), // entered later, older bill
    ], RULES);
    const byAgent = Object.fromEntries(out.map((e) => [e.agent_id, e.status]));
    assert.deepEqual(byAgent, { riya: 'counted', karan: 'duplicate' });
  });

  it('split bills (same day, next day, two days later) are added to the counted bill\'s value', () => {
    const out = classifyEntries([
      entry({ bill_date: '2026-01-12', purchase_amount: 900000 }),
      entry({ bill_date: '2026-01-12', purchase_amount: 900000 }),
      entry({ bill_date: '2026-01-13', purchase_amount: 400000 }),
      entry({ bill_date: '2026-01-14', purchase_amount: 300000 }),
      entry({ bill_date: '2026-01-15', purchase_amount: 9000000 }), // 3 days later → not a split
    ], RULES);
    assert.deepEqual(out.map((e) => e.status), ['counted', 'split', 'split', 'split', 'duplicate']);
    assert.equal(out[0].counted_value, 2500000);
    assert.equal(out[0].counted_bills, 3, '9 + 9 + 4 + 3 lakh = 25 lakh → 3 bills');
    assert.equal(out.reduce((n, e) => n + e.counted_bills, 0), 3, 'the split parts add no bills of their own');
  });

  it('the SAME invoice number entered again is a repeat, not a split: its amount is not added twice', () => {
    const inv = (number, amount) => ({ number, amount });
    const out = classifyEntries([
      entry({ purchase_amount: 800000, invoices: [inv('INV-1', 800000)] }),
      entry({ purchase_amount: 800000, invoices: [inv(' inv-1 ', 800000)] }), // typed again
      entry({ purchase_amount: 300000, invoices: [inv('INV-2', 300000)], bill_date: '2026-01-13' }),
    ], RULES);
    assert.deepEqual(out.map((e) => e.status), ['counted', 'duplicate', 'split']);
    assert.equal(out[0].counted_value, 1100000, '8 + 3 lakh — not 8 + 8 + 3');
    assert.equal(out[0].counted_bills, 1, 'a repeat entry must not lift the bill to ₹15,00,000');
  });

  it('a split entry that repeats one invoice and adds a new one: only the new one is added', () => {
    const inv = (number, amount) => ({ number, amount });
    const out = classifyEntries([
      entry({ purchase_amount: 900000, invoices: [inv('A1', 900000)] }),
      entry({ purchase_amount: 1600000, invoices: [inv('A1', 900000), inv('A2', 700000)] }),
    ], RULES);
    assert.deepEqual(out.map((e) => e.status), ['counted', 'split']);
    assert.equal(out[0].counted_value, 1600000);
    assert.equal(out[0].counted_bills, 2);
  });

  it('₹15,00,000 across two split bills → 2 bills; one bill of ₹25,00,000 → 3', () => {
    const two = classifyEntries([
      entry({ purchase_amount: 800000 }), entry({ purchase_amount: 700000, bill_date: '2026-01-13' }),
    ], RULES);
    assert.equal(two[0].counted_bills, 2);
    const three = classifyEntries([entry({ store_customer_id: '777', purchase_amount: 2500000 })], RULES);
    assert.equal(three[0].counted_bills, 3);
  });

  it('a split bill dated just BEFORE the counted one is still part of it', () => {
    const out = classifyEntries([
      entry({ bill_date: '2026-01-13', purchase_amount: 1000000 }),
      entry({ bill_date: '2026-01-12', purchase_amount: 600000 }),
    ], RULES);
    assert.deepEqual(out.map((e) => e.status), ['counted', 'split']);
    assert.equal(out[0].counted_bills, 2);
  });

  it('every entry names the counted one and its own month', () => {
    const out = classifyEntries([
      entry({ bill_date: '2026-01-31' }), entry({ bill_date: '2026-02-01' }),
    ], RULES);
    assert.equal(out[1].status, 'split');
    assert.equal(out[1].counted_entry_id, out[0].id);
    assert.equal(out[1].counted_bill_date, '2026-01-31');
    assert.deepEqual(out.map((e) => e.month), ['2026-01', '2026-02']);
  });
});

describe('the "first month" rule (23-Dec-2026) — a customer\'s whole first month is one total', () => {
  const NEW = { ...RULES, month_rule_from: '2027-01' };
  let n = 0;
  const bill = (date, amount, over = {}) => {
    n += 1;
    return entry({ bill_date: date, purchase_amount: amount, invoices: [{ number: `M-${n}`, amount }], ...over });
  };

  it('every bill of the first month is added up: 9 + 8 lakh three weeks apart → 17 lakh → 2 bills', () => {
    const out = classifyEntries([bill('2027-01-03', 900000), bill('2027-01-25', 800000)], NEW);
    assert.deepEqual(out.map((e) => [e.status, e.counted_bills]), [['counted', 2], ['split', 0]]);
    assert.equal(out[0].counted_value, 1700000);
    const { agents } = summarizeMonth(out, '2027-01', NEW);
    assert.deepEqual([agents[0].bills, agents[0].customers, agents[0].big_bills], [2, 1, 1]);
  });

  it('the steps: above 0 → 1, 15 lakh → 2, 25 lakh → 3, 50 lakh → 4', () => {
    const month = (...amounts) => classifyEntries(amounts.map((a, i) => bill(`2027-02-${String(2 + i * 9).padStart(2, '0')}`, a)), NEW)[0].counted_bills;
    assert.equal(month(40000), 1);
    assert.equal(month(1000000, 499999), 1);
    assert.equal(month(1000000, 500000), 2);
    assert.equal(month(1000000, 1000000, 500000), 3);
    assert.equal(month(2000000, 2000000, 1000000), 4);
    assert.equal(month(9000000), 4);
  });

  it('a bill in a LATER month is not counted — and says so', () => {
    const out = classifyEntries([bill('2027-01-28', 900000), bill('2027-02-02', 800000)], NEW);
    // Under the old rule these two (5 days apart) were NOT a split either; now the reason is the month.
    assert.deepEqual(out.map((e) => [e.status, e.counted_bills]), [['counted', 1], ['later_month', 0]]);
    const feb = summarizeMonth(out, '2027-02', NEW);
    assert.deepEqual([feb.totals.bills, feb.totals.removed, feb.totals.amount], [0, 1, 0]);
  });

  it('31-Jan and 1-Feb: next day, but another month → not added (the old 2-day rule would have)', () => {
    const rows = [bill('2027-01-31', 900000), bill('2027-02-01', 800000)];
    assert.deepEqual(classifyEntries(rows, NEW).map((e) => e.status), ['counted', 'later_month']);
    assert.deepEqual(classifyEntries(rows, { ...RULES, month_rule_from: null }).map((e) => e.status), ['counted', 'split']);
  });

  it('months BEFORE the start month are worked out exactly as before', () => {
    const rows = [bill('2026-12-03', 900000), bill('2026-12-25', 800000), bill('2026-12-04', 700000)];
    const out = classifyEntries(rows, NEW);
    // Old rule: only the bill within 2 days is added (9 + 7 = 16 lakh → 2); the one 22 days later is a duplicate.
    assert.deepEqual(out.map((e) => e.status), ['counted', 'duplicate', 'split']);
    assert.deepEqual([out[0].counted_value, out[0].counted_bills], [1600000, 2]);
  });

  it('a customer first counted before the start stays on the old rule in later months too', () => {
    const out = classifyEntries([bill('2026-12-30', 50000), bill('2027-01-15', 60000)], NEW);
    assert.deepEqual(out.map((e) => e.status), ['counted', 'duplicate']);
  });

  it('the same invoice entered twice in the month is not added twice', () => {
    const rows = [bill('2027-03-02', 900000), bill('2027-03-09', 900000, { invoices: [{ number: 'SAME-1', amount: 900000 }] }),
      bill('2027-03-20', 900000, { invoices: [{ number: 'same -1', amount: 900000 }] })];
    const out = classifyEntries(rows, NEW);
    assert.deepEqual(out.map((e) => e.status), ['counted', 'split', 'duplicate']);
    assert.equal(out[0].counted_value, 1800000);
  });
});

describe('summarizeMonth — per CRM user', () => {
  it('60 bills → every bill at ₹100 = ₹6,000 (not in pieces)', () => {
    const rows = [];
    for (let i = 0; i < 60; i += 1) rows.push(entry({ store_customer_id: `C${i}` }));
    const { agents, totals } = summarizeMonth(classifyEntries(rows, RULES), '2026-01', RULES);
    assert.equal(agents.length, 1);
    assert.equal(agents[0].bills, 60);
    assert.equal(agents[0].rate, 100);
    assert.equal(agents[0].amount, 6000);
    assert.equal(totals.amount, 6000);
  });

  it('24 bills → ₹50 each; the 25th lifts ALL of them to ₹75', () => {
    const mk = (n) => {
      const rows = [];
      for (let i = 0; i < n; i += 1) rows.push(entry({ store_customer_id: `S${n}-${i}` }));
      return summarizeMonth(classifyEntries(rows, RULES), '2026-01', RULES).agents[0];
    };
    assert.equal(mk(24).amount, 24 * 50);
    assert.equal(mk(25).amount, 25 * 75);
  });

  it('a big bill\'s extra count helps reach the next slab', () => {
    const rows = [];
    for (let i = 0; i < 23; i += 1) rows.push(entry({ store_customer_id: `B${i}` }));
    rows.push(entry({ store_customer_id: 'BIG', purchase_amount: 2600000 })); // counts as 3
    const a = summarizeMonth(classifyEntries(rows, RULES), '2026-01', RULES).agents[0];
    assert.equal(a.customers, 24);
    assert.equal(a.big_bills, 1);
    assert.equal(a.bills, 26);
    assert.equal(a.rate, 75);
    assert.equal(a.amount, 26 * 75);
  });

  it('duplicates are shown against whoever entered them but pay nothing', () => {
    const rows = [
      entry({ agent_id: 'riya', agent_name: 'Riya' }),
      entry({ agent_id: 'karan', agent_name: 'Karan', bill_date: '2026-01-25' }), // Riya's customer again
      entry({ agent_id: 'karan', agent_name: 'Karan', store_customer_id: '900' }),
    ];
    const { agents, totals } = summarizeMonth(classifyEntries(rows, RULES), '2026-01', RULES);
    const by = Object.fromEntries(agents.map((a) => [a.agent_id, a]));
    assert.deepEqual([by.riya.bills, by.riya.removed, by.riya.amount], [1, 0, 50]);
    assert.deepEqual([by.karan.entries, by.karan.bills, by.karan.removed, by.karan.amount], [2, 1, 1, 50]);
    assert.deepEqual([totals.entries, totals.bills, totals.removed, totals.amount], [3, 2, 1, 100]);
  });

  it('a customer counted in January is not counted again in February', () => {
    const all = classifyEntries([
      entry({ bill_date: '2026-01-10' }), entry({ bill_date: '2026-02-10' }),
    ], RULES);
    assert.equal(summarizeMonth(all, '2026-01', RULES).totals.bills, 1);
    const feb = summarizeMonth(all, '2026-02', RULES);
    assert.equal(feb.totals.bills, 0);
    assert.equal(feb.totals.removed, 1);
    assert.equal(feb.totals.amount, 0);
  });

  it('a month with nothing is empty, not an error', () => {
    const r = summarizeMonth([], '2026-03', RULES);
    assert.deepEqual(r.agents, []);
    assert.equal(r.totals.amount, 0);
  });
});

describe('Conversion report CSV — the old site\'s export', () => {
  const rec = (over = {}) => ({
    agent_name: 'Riya CRM', emp_code: 'E-7', lead_name: 'Anita Sharma', phone: '+919811100055',
    email: 'anita@example.com', city: 'Ludhiana', source: 'Website', notes: 'Wants a set',
    conversion_type: 'purchase', store_customer_id: '001', customer_mobile: '9220595959',
    showroom_code: 'CHK', kitty_entries: [], kitty_enrolment_date: null,
    invoices: [{ number: 'INV-1', amount: 42000 }], bill_date: '2026-01-12',
    bill_url: 'https://bills.example.com/1.pdf', lead_created_on: '2026-01-02', converted_on: '2026-01-12',
    ...over,
  });
  const parse = (csv) => csv.trim().split('\n').map((l) => l.slice(1, -1).split('","'));

  it('has exactly the old 23 columns, in the old order', () => {
    assert.deepEqual(CONVERSION_CSV_HEADERS, [
      'CRM Name', 'Emp Code', 'Lead Name', 'Mobile', 'Email', 'City', 'Source', 'Notes',
      'Converted To', 'Customer ID', 'ID Wala Mobile', 'Showroom Code',
      'Item Type', 'Kitty Group No', 'Kitty Acc No', 'Kitty Amount', 'Kitty Enrolment Date',
      'Invoice No', 'Purchase Amount', 'Bill Date',
      'Bill URL', 'Created At', 'Converted On',
    ]);
    assert.deepEqual(parse(buildConversionCsv([]))[0], CONVERSION_CSV_HEADERS);
  });

  it('a purchase with two invoices → two lines, each with its own invoice and amount', () => {
    const rows = parse(buildConversionCsv([rec({
      invoices: [{ number: 'INV-1', amount: 42000 }, { number: 'INV-2', amount: 8000.5 }],
    })]));
    assert.equal(rows.length, 3);
    assert.deepEqual(rows[1], [
      'Riya CRM', 'E-7', 'Anita Sharma', '9811100055', 'anita@example.com', 'Ludhiana', 'Website', 'Wants a set',
      'purchase', '001', '9220595959', 'CHK',
      'Purchase', '', '', '', '', 'INV-1', '42000', '12-Jan-2026',
      'https://bills.example.com/1.pdf', '02-Jan-2026', '12-Jan-2026',
    ]);
    assert.deepEqual(rows[2].slice(12, 20), ['Purchase', '', '', '', '', 'INV-2', '8000.5', '12-Jan-2026']);
  });

  it('"Both" → its kitty lines first, then its invoice lines', () => {
    const rows = parse(buildConversionCsv([rec({
      conversion_type: 'both',
      kitty_entries: [{ group_no: 'G-12', account_no: 'A-1', amount: 5000 }],
      kitty_enrolment_date: '2026-01-10',
    })]));
    assert.deepEqual(rows.map((r) => r[12]), ['Item Type', 'Kitty', 'Purchase']);
    assert.deepEqual(rows[1].slice(13, 20), ['G-12', 'A-1', '5000', '10-Jan-2026', '', '', '']);
  });

  it('quotes are doubled and a formula-looking cell is neutered', () => {
    const csv = buildConversionCsv([rec({ notes: 'said "ok"', lead_name: '=HYPERLINK(1)' })]);
    assert.ok(csv.includes('"said ""ok"""'));
    assert.ok(csv.includes('"\'=HYPERLINK(1)"'));
  });
});

// ── Part 2 — the API ─────────────────────────────────────────────────────────────────────────
const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zzin-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SKIP = 'lead_conversions not migrated yet — run: npm run migrate:all';
const ids = {};
const tokens = {};
let server;
let BASE;
let ready = false;

async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, {
    method, headers: h, body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json, text, headers: res.headers };
}

const mint = (id, tenantId, role) => signAccessToken({
  id, tenant_id: tenantId, branch_id: null, role, name: role, email: `${role}@x`, token_version: 1,
});

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like); // cascades conversions
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.branches WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

// tenantContext COMMITs on the response 'finish' event — wait for a write to be visible.
async function settled(read, want) {
  for (let i = 0; i < 40; i += 1) {
    // eslint-disable-next-line no-await-in-loop
    if (JSON.stringify(await read()) === JSON.stringify(want)) return;
    // eslint-disable-next-line no-await-in-loop
    await new Promise((r) => setTimeout(r, 25));
  }
}

before(async () => {
  ready = (await adminPool.query(`SELECT to_regclass('anvatrix.lead_conversions') AS t`)).rows[0].t != null;
  if (!ready) return;
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  const adminUser = (await adminPool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app' || adminUser !== 'anvatrix_platform_app') {
    throw new Error(`RLS roles not active (app=${appUser}, admin=${adminUser}).`);
  }
  await sweep();

  const mkTenant = async (label) => (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email, industry) VALUES ($1,$2,$3,$4) RETURNING id`,
    [`${PREFIX}${RUN}-${label}`, `ZZIN ${label}`, `${PREFIX}${RUN}-${label}@zzin.invalid`, 'real_estate'],
  )).rows[0].id;
  ids.tenantA = await mkTenant('a');
  ids.tenantB = await mkTenant('b');

  let n = 0;
  const mkUser = async (tenant, role, label) => {
    n += 1;
    return (await adminPool.query(
      `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, emp_code)
       VALUES ($1,$2,$3,$4,$5,$6,$7) RETURNING id`,
      [tenant, role, `ZZIN ${label}`, `93${String(Date.now() % 1e6).padStart(6, '0')}${String(n).padStart(2, '0')}`,
       `${PREFIX}${RUN}-${label}@zzin.invalid`, 'x_not_a_real_password_hash', `ZZ-${label}`],
    )).rows[0].id;
  };
  ids.owner = await mkUser(ids.tenantA, 'super_admin', 'owner');
  ids.admin = await mkUser(ids.tenantA, 'admin', 'admin');
  ids.manager = await mkUser(ids.tenantA, 'manager', 'manager');
  ids.riya = await mkUser(ids.tenantA, 'user', 'riya');
  ids.karan = await mkUser(ids.tenantA, 'user', 'karan');
  ids.ownerB = await mkUser(ids.tenantB, 'super_admin', 'ownerb');

  ids.chk = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code) VALUES ($1,$2,$3) RETURNING id`,
    [ids.tenantA, `ZZIN Chandigarh ${RUN}`, `CHK${RUN}`.toUpperCase()])).rows[0].id;
  ids.code = `CHK${RUN}`.toUpperCase();

  let lead = 0;
  // One Won lead + one conversion on it, entered `minute` minutes into the run (the entry order).
  const mkConversion = async (agent, {
    custId, type = 'purchase', amount = 50000, billDate = '2026-01-12', minute, kitty = 0,
  }) => {
    lead += 1;
    const customerId = (await adminPool.query(
      `INSERT INTO anvatrix.customers (tenant_id, name, phone_e164, city, notes, assigned_agent_id, lifecycle_stage, won_at)
       VALUES ($1,$2,$3,'Chandigarh','zz note',$4,'won', now()) RETURNING id`,
      [ids.tenantA, `ZZIN Lead ${lead}`, `+9198${String(lead).padStart(8, '0')}`, agent])).rows[0].id;
    const purchase = type !== 'kitty';
    await adminPool.query(
      `INSERT INTO anvatrix.lead_conversions
         (tenant_id, customer_id, branch_id, showroom_name, conversion_type, store_customer_id, customer_mobile,
          kitty_entries, kitty_amount, kitty_enrolment_date, invoices, purchase_amount, bill_date,
          agent_id, recorded_by, created_at)
       VALUES ($1,$2,$3,'ZZIN Chandigarh',$4,$5,'9220595959',$6::jsonb,$7,$8,$9::jsonb,$10,$11,$12,$12,
               timestamptz '2026-01-01 00:00+00' + make_interval(mins => $13))`,
      [ids.tenantA, customerId, ids.chk, type, custId,
       JSON.stringify(type === 'purchase' ? [] : [{ group_no: 'G-1', account_no: 'A-1', amount: kitty || 5000 }]),
       type === 'purchase' ? 0 : (kitty || 5000), type === 'purchase' ? null : billDate,
       JSON.stringify(purchase ? [{ number: `INV-${lead}`, amount }] : []),
       purchase ? amount : 0, purchase ? billDate : null, agent, minute]);
  };
  // January 2026:
  await mkConversion(ids.riya, { custId: '001', minute: 1 });                                  // counted, 1
  await mkConversion(ids.karan, { custId: '001', billDate: '2026-01-25', minute: 2 });        // duplicate of Riya's
  await mkConversion(ids.riya, { custId: '002', amount: 900000, minute: 3 });                 // counted…
  await mkConversion(ids.riya, { custId: '002', amount: 700000, billDate: '2026-01-13', minute: 4 }); // …split → 16 lakh → 2
  await mkConversion(ids.karan, { custId: '003', amount: 2500000, minute: 5 });               // counted, 3
  await mkConversion(ids.karan, { custId: '004', type: 'kitty', minute: 6 });                 // kitty → nothing
  await mkConversion(ids.karan, { custId: '005', type: 'both', amount: 10000, minute: 7 });   // counted, 1 (purchase half)
  // February 2026: Riya's customer 001 comes back → still a duplicate.
  await mkConversion(ids.riya, { custId: '001', billDate: '2026-02-03', minute: 8 });

  tokens.owner = mint(ids.owner, ids.tenantA, 'super_admin');
  tokens.admin = mint(ids.admin, ids.tenantA, 'admin');
  tokens.manager = mint(ids.manager, ids.tenantA, 'manager');
  tokens.riya = mint(ids.riya, ids.tenantA, 'user');
  tokens.karan = mint(ids.karan, ids.tenantA, 'user');
  tokens.ownerB = mint(ids.ownerB, ids.tenantB, 'super_admin');

  await new Promise((resolve) => { server = app.listen(0, resolve); });
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    if (server) await new Promise((resolve) => server.close(resolve));
    await new Promise((r) => setTimeout(r, 300));
    if (ready) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('GET /v1/incentives', () => {
  it('January: per CRM user, with the owner\'s rules applied', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/incentives?month=2026-01', { token: tokens.owner });
    assert.equal(r.status, 200);
    assert.equal(r.json.available, true);
    assert.equal(r.json.month, '2026-01');
    assert.equal(r.json.rules.is_default, true);
    assert.equal(r.json.can_edit_rules, true);
    const by = Object.fromEntries(r.json.agents.map((a) => [a.agent_id, a]));
    // Riya: customer 001 (1) + customer 002 (9 + 7 lakh split → 2) = 3 bills × ₹50.
    assert.deepEqual(
      [by[ids.riya].entries, by[ids.riya].customers, by[ids.riya].big_bills, by[ids.riya].removed,
       by[ids.riya].bills, by[ids.riya].rate, by[ids.riya].amount],
      [3, 2, 1, 1, 3, 50, 150]);
    // Karan: 001 again (duplicate, 0) + 003 at 25 lakh (3) + 005 purchase half (1) = 4 × ₹50. Kitty: nothing.
    assert.deepEqual(
      [by[ids.karan].entries, by[ids.karan].customers, by[ids.karan].big_bills, by[ids.karan].removed,
       by[ids.karan].bills, by[ids.karan].amount],
      [3, 2, 1, 1, 4, 200]);
    assert.equal(by[ids.karan].agent_name, 'ZZIN karan');
    assert.equal(by[ids.karan].emp_code, 'ZZ-karan');
    assert.deepEqual([r.json.totals.bills, r.json.totals.removed, r.json.totals.amount], [7, 2, 350]);

    // The entries explain themselves.
    assert.equal(r.json.entries.length, 6, 'the kitty-only entry is not listed');
    const dup = r.json.entries.find((e) => e.status === 'duplicate');
    assert.equal(dup.agent_id, ids.karan);
    assert.equal(dup.unique_id, `${ids.code}-001`);
    assert.equal(dup.unique_id_2, `${ids.code}-001-25Jan2026-9220595959`);
    assert.equal(dup.counted_agent_name, 'ZZIN riya');
    assert.equal(dup.counted_bill_date, '2026-01-12');
    const split = r.json.entries.find((e) => e.status === 'split');
    assert.equal(split.purchase_amount, 700000);
    const big = r.json.entries.find((e) => e.counted_bills === 3);
    assert.equal(big.counted_value, 2500000);
  });

  it('February: the returning customer is still a duplicate → nothing to pay', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/incentives?month=2026-02', { token: tokens.admin });
    assert.equal(r.status, 200);
    assert.equal(r.json.can_edit_rules, true, 'an admin can change the rules too (23-Dec-2026, owner request)');
    assert.deepEqual([r.json.totals.entries, r.json.totals.bills, r.json.totals.removed, r.json.totals.amount],
      [1, 0, 1, 0]);
  });

  it('defaults to the current month; refuses a bad month', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/incentives', { token: tokens.owner });
    assert.equal(r.status, 200);
    assert.match(r.json.month, /^\d{4}-\d{2}$/);
    assert.equal((await api('GET', '/v1/incentives?month=2026-13', { token: tokens.owner })).status, 400);
    assert.equal((await api('GET', '/v1/incentives?month=jan', { token: tokens.owner })).status, 400);
  });

  it('the workspace view says so, and keeps its shape', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/incentives?month=2026-01', { token: tokens.owner });
    assert.equal(r.json.scope, 'all');
    assert.ok(r.json.entries.every((e) => !('counted_agent_id' in e)), 'the scoping id is not sent out');
  });

  // 21-Dec-2026, owner request: every CRM user sees their own incentive — and only their own.
  it('a CRM user sees only their own incentive', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/incentives?month=2026-01', { token: tokens.riya });
    assert.equal(r.status, 200);
    assert.equal(r.json.scope, 'mine');
    assert.equal(r.json.can_edit_rules, false);
    assert.equal(r.json.rules.slabs.length > 0, true, 'they can read the slabs they are paid by');
    // Same numbers the owner sees for Riya: 3 bills x Rs 50.
    assert.equal(r.json.agents.length, 1);
    assert.equal(r.json.agents[0].agent_id, ids.riya);
    assert.deepEqual([r.json.agents[0].bills, r.json.agents[0].rate, r.json.agents[0].amount], [3, 50, 150]);
    assert.deepEqual(r.json.totals, { entries: 3, customers: 2, big_bills: 1, removed: 1, bills: 3, amount: 150 });
    assert.equal(r.json.entries.length, 3);
    assert.ok(r.json.entries.every((e) => e.agent_id === ids.riya), 'no entry of anyone else');
    const text = JSON.stringify(r.json);
    assert.equal(text.includes(ids.karan), false, 'the other CRM user is nowhere in the answer');
    assert.equal(text.includes('ZZIN karan'), false);
    assert.ok(r.json.entries.every((e) => !('counted_agent_id' in e)));
  });

  it('a duplicate does not tell a CRM user whose bill it repeats', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/incentives?month=2026-01', { token: tokens.karan });
    assert.equal(r.status, 200);
    assert.deepEqual([r.json.totals.bills, r.json.totals.removed, r.json.totals.amount], [4, 1, 200]);
    const dup = r.json.entries.find((e) => e.status === 'duplicate');
    assert.equal(dup.agent_id, ids.karan);
    assert.equal(dup.counted_agent_name, null, 'Riya is not named to Karan');
    assert.equal(dup.counted_bill_date, '2026-01-12', 'but the date of the bill it repeats is shown');
    assert.equal(JSON.stringify(r.json).includes('ZZIN riya'), false);
    // Their own repeat is their own business: February's duplicate of Riya's own bill names her.
    const feb = await api('GET', '/v1/incentives?month=2026-02', { token: tokens.riya });
    assert.equal(feb.json.entries.length, 1);
    assert.equal(feb.json.entries[0].status, 'duplicate');
    assert.equal(feb.json.entries[0].counted_agent_name, 'ZZIN riya');
    assert.deepEqual([feb.json.totals.bills, feb.json.totals.amount], [0, 0]);
  });

  it('someone with no bills gets an empty personal view, not an error', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/incentives?month=2026-01', { token: tokens.manager });
    assert.equal(r.status, 200);
    assert.equal(r.json.scope, 'mine');
    assert.deepEqual(r.json.agents, []);
    assert.deepEqual(r.json.entries, []);
    assert.deepEqual(r.json.totals, { entries: 0, customers: 0, big_bills: 0, removed: 0, bills: 0, amount: 0 });
  });

  it('needs a login; another company sees none of it', async (t) => {
    if (!ready) return t.skip(SKIP);
    assert.equal((await api('GET', '/v1/incentives?month=2026-01')).status, 401);
    const other = await api('GET', '/v1/incentives?month=2026-01', { token: tokens.ownerB });
    assert.equal(other.status, 200);
    assert.deepEqual(other.json.agents, []);
    assert.deepEqual(other.json.entries, []);
  });
});

describe('incentive rules API', () => {
  const custom = {
    slabs: [{ from: 0, rate: 60 }, { from: 5, rate: 90 }],
    big_bill_tiers: [{ amount: 500000, bills: 2 }, { amount: 2000000, bills: 5 }],
    split_window_days: 2,
  };

  it('a manager or a CRM user may not change them', async (t) => {
    if (!ready) return t.skip(SKIP);
    assert.equal((await api('PUT', '/v1/incentives/rules', { token: tokens.manager, body: custom })).status, 403);
    assert.equal((await api('PUT', '/v1/incentives/rules', { token: tokens.riya, body: custom })).status, 403);
    const r = await api('GET', '/v1/incentives/rules', { token: tokens.admin });
    assert.equal(r.status, 200);
    assert.equal(r.json.rules.is_default, true);
    assert.equal((await api('GET', '/v1/incentives?month=2026-01', { token: tokens.manager })).json.can_edit_rules, false);
  });

  it('an ADMIN can change every number too (23-Dec-2026, owner request)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const body = {
      slabs: DEFAULT_RULES.slabs,
      big_bill_tiers: [{ amount: 1500000, bills: 2 }, { amount: 2500000, bills: 3 }, { amount: 6000000, bills: 4 }],
      split_window_days: 2,
      month_rule_from: '2026-11',
      call_rule: { enabled: true, max_days: 45 },
      min_bill_amount: 500,
    };
    const saved = await api('PUT', '/v1/incentives/rules', { token: tokens.admin, body });
    assert.equal(saved.status, 200);
    assert.equal(saved.json.rules.is_default, false);
    assert.deepEqual(saved.json.rules.big_bill_tiers[2], { amount: 6000000, bills: 4 });
    assert.deepEqual([saved.json.rules.month_rule_from, saved.json.rules.call_rule, saved.json.rules.min_bill_amount],
      ['2026-11', { enabled: true, max_days: 45 }, 500]);
    const stored = async () => (await adminPool.query(
      `SELECT settings->'incentive_rules'->>'month_rule_from' AS m FROM anvatrix.tenants WHERE id = $1`, [ids.tenantA])).rows[0].m;
    await settled(stored, '2026-11');
    // An app from before 23-Dec-2026 sends only the three old fields: the showroom-bill settings
    // it does not know about stay exactly as saved (not back to their defaults).
    const old = await api('PUT', '/v1/incentives/rules', {
      token: tokens.owner,
      body: { slabs: DEFAULT_RULES.slabs, big_bill_tiers: [{ amount: 1500000, bills: 2 }], split_window_days: 2 },
    });
    assert.equal(old.status, 200);
    assert.deepEqual(
      [old.json.rules.big_bill_tiers.length, old.json.rules.month_rule_from, old.json.rules.call_rule, old.json.rules.min_bill_amount],
      [1, '2026-11', { enabled: true, max_days: 45 }, 500]);
    // …and an explicit null still switches the link's start month off.
    const off = await api('PUT', '/v1/incentives/rules', { token: tokens.admin, body: { ...body, month_rule_from: null } });
    assert.deepEqual([off.status, off.json.rules.month_rule_from], [200, null]);
    await settled(stored, null);
    // Put it back so the tests below start from nothing saved.
    await adminPool.query(`UPDATE anvatrix.tenants SET settings = settings - 'incentive_rules' WHERE id = $1`, [ids.tenantA]);
  });

  it('a rule set that makes no sense is refused with the reason', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('PUT', '/v1/incentives/rules', {
      token: tokens.owner,
      body: { ...custom, big_bill_tiers: [{ amount: 500000, bills: 3 }, { amount: 900000, bills: 2 }] },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.detail, 'big_bill_count_must_increase');
  });

  it('a saved rule changes the incentive, keeps other settings, and can be put back', async (t) => {
    if (!ready) return t.skip(SKIP);
    await adminPool.query(
      `UPDATE anvatrix.tenants SET settings = COALESCE(settings,'{}'::jsonb) || '{"zz_other":"keep"}'::jsonb WHERE id = $1`,
      [ids.tenantA]);
    const saved = await api('PUT', '/v1/incentives/rules', { token: tokens.owner, body: custom });
    assert.equal(saved.status, 200);
    assert.equal(saved.json.rules.is_default, false);
    assert.deepEqual(saved.json.rules.big_bill_tiers, custom.big_bill_tiers);
    const stored = async () => (await adminPool.query(
      `SELECT settings->'incentive_rules'->'slabs'->0->>'rate' AS rate, settings->>'zz_other' AS other
         FROM anvatrix.tenants WHERE id = $1`, [ids.tenantA])).rows[0];
    await settled(stored, { rate: '60', other: 'keep' });
    assert.deepEqual(await stored(), { rate: '60', other: 'keep' });

    const r = await api('GET', '/v1/incentives?month=2026-01', { token: tokens.owner });
    const by = Object.fromEntries(r.json.agents.map((a) => [a.agent_id, a]));
    // Riya: 001 (1) + 002 at 16 lakh (now 2: ≥5 lakh, <20 lakh) = 3 → below 5 → ₹60.
    assert.deepEqual([by[ids.riya].bills, by[ids.riya].rate, by[ids.riya].amount], [3, 60, 180]);
    // Karan: 003 at 25 lakh (now 5) + 005 (1) = 6 → 5+ → ₹90.
    assert.deepEqual([by[ids.karan].bills, by[ids.karan].rate, by[ids.karan].amount], [6, 90, 540]);

    const back = await api('PUT', '/v1/incentives/rules', {
      token: tokens.owner,
      body: { slabs: DEFAULT_RULES.slabs, big_bill_tiers: DEFAULT_RULES.big_bill_tiers, split_window_days: 2 },
    });
    assert.equal(back.status, 200);
    await settled(async () => (await stored()).rate, '50');
  });
});

describe('GET /v1/incentives/conversions/export', () => {
  it('downloads the old site\'s CSV: one line per kitty / invoice', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/incentives/conversions/export', { token: tokens.owner });
    assert.equal(r.status, 200);
    assert.match(r.headers.get('content-type'), /text\/csv/);
    assert.match(r.headers.get('content-disposition'), /attachment; filename="conversion-report-\d{4}-\d{2}-\d{2}\.csv"/);
    const lines = r.text.replace(/^\uFEFF/, '').trim().split('\n');
    assert.equal(lines[0], CONVERSION_CSV_HEADERS.map((h) => `"${h}"`).join(','));
    // 8 conversions: 6 purchase (1 line each) + 1 kitty (1) + 1 both (2) = 9 lines.
    assert.equal(lines.length - 1, 9);
    const first = lines[1].slice(1, -1).split('","');
    assert.deepEqual(first.slice(0, 4), ['ZZIN riya', 'ZZ-riya', 'ZZIN Lead 1', '9800000001']);
    assert.deepEqual(first.slice(8, 13), ['purchase', '001', '9220595959', ids.code, 'Purchase']);
    assert.deepEqual(first.slice(17, 20), ['INV-1', '50000', '12-Jan-2026']);
    assert.equal(first[5], 'Chandigarh');
    assert.equal(first[22], '01-Jan-2026', 'Converted On = the day the conversion was entered (IST)');
    assert.equal(lines.filter((l) => l.includes('"Kitty"')).length, 2);
  });

  it('?from / ?to filter on the day the conversion was entered', async (t) => {
    if (!ready) return t.skip(SKIP);
    const none = await api('GET', '/v1/incentives/conversions/export?from=2026-03-01&to=2026-03-31', { token: tokens.admin });
    assert.equal(none.status, 200);
    assert.equal(none.text.replace(/^\uFEFF/, '').trim().split('\n').length, 1, 'header only');
    const all = await api('GET', '/v1/incentives/conversions/export?from=2026-01-01&to=2026-01-01', { token: tokens.admin });
    assert.equal(all.text.trim().split('\n').length - 1, 9);
  });

  it('refuses bad dates, a backwards range, and non-admins; another company gets only the header', async (t) => {
    if (!ready) return t.skip(SKIP);
    const get = (q, token) => api('GET', `/v1/incentives/conversions/export${q}`, { token });
    assert.equal((await get('?from=2026-1-1', tokens.owner)).status, 400);
    assert.equal((await get('?from=2026-02-01&to=2026-01-01', tokens.owner)).status, 400);
    assert.equal((await get('', tokens.manager)).status, 403);
    assert.equal((await get('', tokens.riya)).status, 403);
    const other = await get('', tokens.ownerB);
    assert.equal(other.status, 200);
    assert.equal(other.text.replace(/^\uFEFF/, '').trim().split('\n').length, 1);
  });
});
