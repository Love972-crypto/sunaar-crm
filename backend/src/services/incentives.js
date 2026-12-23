// ============================================================================
// CRM incentive — the owner's rules (20-Dec-2026), as pure functions.
// ============================================================================
// The incentive is paid per BILL, and a "bill" here is a CUSTOMER, not an invoice:
//
//   1. Only Purchase conversions count (a Kitty earns no incentive; of a "Both" only the
//      purchase half is looked at).
//   2. Unique ID = showroom code + the showroom's Customer ID (e.g. CHK-001). Across the whole
//      data, for all time, the FIRST entry of a Unique ID is the one that counts; every later
//      entry of the same ID is a duplicate and is left out of the bill count. (The owner's second
//      ID — showroom-customer-date-mobile — can only repeat where the first one already does, so
//      removing the first kind removes the second kind too. It is still shown, for checking.)
//   3. Split bills: customers split one big purchase into several bills, the same day or a day or
//      two later, to stay under the document limit. So the later entries of the same Unique ID
//      whose bill date is within `split_window_days` of the counted one are ADDED to its value.
//   4. Big bill: when that value reaches a tier (default ₹15,00,000 → 2 bills, ₹25,00,000 → 3
//      bills) the customer counts as that many bills.
//   5. Per CRM user per calendar month (the month of the counted entry's bill date): the bill
//      count picks ONE slab rate (default 0–24 → ₹50, 25–49 → ₹75, 50–99 → ₹100, 100+ → ₹125)
//      and every bill is paid at that rate.
//
// "First" means first ENTERED (created_at), not earliest bill date: a customer already counted —
// and paid for — must not move to another person or month because someone later enters an older bill.
//
// Nothing here touches the database, so the rules are unit-tested exactly as written above.

const DEFAULT_RULES = Object.freeze({
  slabs: Object.freeze([
    Object.freeze({ from: 0, rate: 50 }),
    Object.freeze({ from: 25, rate: 75 }),
    Object.freeze({ from: 50, rate: 100 }),
    Object.freeze({ from: 100, rate: 125 }),
  ]),
  big_bill_tiers: Object.freeze([
    Object.freeze({ amount: 1500000, bills: 2 }),
    Object.freeze({ amount: 2500000, bills: 3 }),
    Object.freeze({ amount: 5000000, bills: 4 }),
  ]),
  split_window_days: 2,
  // 23-Dec-2026, owner request — the "first month" rule. For a customer whose first bill is in
  // this month or later, EVERY bill of that first calendar month is added up and the total
  // decides the bill count; a bill in a later month is not counted. Customers whose first bill
  // is in an earlier month keep the old rule (split bills within split_window_days), so no
  // earlier month's incentive changes. null = the old rule for everybody.
  month_rule_from: '2027-01',
  // When bills come from the ERP by themselves (services/erpBillMatch.js): the CRM person must
  // have spoken to the customer on or before the bill's date — any time before when max_days is
  // 0, otherwise within that many days — and the bill must be above min_bill_amount.
  call_rule: Object.freeze({ enabled: true, max_days: 0 }),
  min_bill_amount: 0,
});

const MAX_TIERS = 5;
const MAX_SLABS = 10;

const isInt = (n) => Number.isInteger(n);
const toPaise = (n) => Math.round((Number(n) || 0) * 100);

// What the owner may save. Returns { rules } or { error } (a short reason for the form).
function validateRules(raw) {
  if (!raw || typeof raw !== 'object') return { error: 'rules_required' };

  const tiersIn = Array.isArray(raw.big_bill_tiers) ? raw.big_bill_tiers : null;
  if (!tiersIn || tiersIn.length > MAX_TIERS) return { error: 'invalid_big_bill_tiers' };
  const tiers = [];
  for (const t of tiersIn) {
    const amount = Number(t && t.amount);
    const bills = Number(t && t.bills);
    if (!(amount > 0) || amount > 999999999999) return { error: 'invalid_big_bill_amount' };
    if (!isInt(bills) || bills < 2 || bills > 20) return { error: 'invalid_big_bill_count' };
    tiers.push({ amount: Math.round(amount * 100) / 100, bills });
  }
  tiers.sort((a, b) => a.amount - b.amount);
  for (let i = 1; i < tiers.length; i += 1) {
    // A bigger bill must never count for fewer bills than a smaller one.
    if (tiers[i].amount === tiers[i - 1].amount) return { error: 'duplicate_big_bill_amount' };
    if (tiers[i].bills <= tiers[i - 1].bills) return { error: 'big_bill_count_must_increase' };
  }

  const slabsIn = Array.isArray(raw.slabs) ? raw.slabs : null;
  if (!slabsIn || slabsIn.length === 0 || slabsIn.length > MAX_SLABS) return { error: 'invalid_slabs' };
  const slabs = [];
  for (const s of slabsIn) {
    const from = Number(s && s.from);
    const rate = Number(s && s.rate);
    if (!isInt(from) || from < 0 || from > 100000) return { error: 'invalid_slab_from' };
    if (!(rate >= 0) || rate > 1000000) return { error: 'invalid_slab_rate' };
    slabs.push({ from, rate: Math.round(rate * 100) / 100 });
  }
  slabs.sort((a, b) => a.from - b.from);
  if (slabs[0].from !== 0) return { error: 'first_slab_must_start_at_zero' };
  for (let i = 1; i < slabs.length; i += 1) {
    if (slabs[i].from === slabs[i - 1].from) return { error: 'duplicate_slab_from' };
  }

  const win = raw.split_window_days === undefined ? DEFAULT_RULES.split_window_days : Number(raw.split_window_days);
  if (!isInt(win) || win < 0 || win > 7) return { error: 'invalid_split_window_days' };

  let monthFrom = raw.month_rule_from === undefined ? DEFAULT_RULES.month_rule_from : raw.month_rule_from;
  if (monthFrom === '') monthFrom = null;
  if (monthFrom !== null && !/^\d{4}-(0[1-9]|1[0-2])$/.test(String(monthFrom))) return { error: 'invalid_month_rule_from' };

  const callIn = raw.call_rule === undefined ? DEFAULT_RULES.call_rule : raw.call_rule;
  if (!callIn || typeof callIn !== 'object' || typeof callIn.enabled !== 'boolean') return { error: 'invalid_call_rule' };
  const maxDays = callIn.max_days === undefined ? 0 : Number(callIn.max_days);
  if (!isInt(maxDays) || maxDays < 0 || maxDays > 3650) return { error: 'invalid_call_rule_days' };

  const minBill = raw.min_bill_amount === undefined ? DEFAULT_RULES.min_bill_amount : Number(raw.min_bill_amount);
  if (!(minBill >= 0) || minBill > 999999999999) return { error: 'invalid_min_bill_amount' };

  return {
    rules: {
      slabs,
      big_bill_tiers: tiers,
      split_window_days: win,
      month_rule_from: monthFrom,
      call_rule: { enabled: callIn.enabled, max_days: maxDays },
      min_bill_amount: Math.round(minBill * 100) / 100,
    },
  };
}

// The rules in force: what was saved, or the defaults when nothing valid is stored.
function rulesFromSettings(settings) {
  const saved = settings && settings.incentive_rules;
  if (saved && typeof saved === 'object') {
    const v = validateRules(saved);
    if (v.rules) return { ...v.rules, is_default: false };
  }
  return {
    slabs: DEFAULT_RULES.slabs.map((s) => ({ ...s })),
    big_bill_tiers: DEFAULT_RULES.big_bill_tiers.map((t) => ({ ...t })),
    split_window_days: DEFAULT_RULES.split_window_days,
    month_rule_from: DEFAULT_RULES.month_rule_from,
    call_rule: { ...DEFAULT_RULES.call_rule },
    min_bill_amount: DEFAULT_RULES.min_bill_amount,
    is_default: true,
  };
}

// The slab rate for a month's bill count (one rate for ALL the bills).
function slabRate(rules, bills) {
  let rate = rules.slabs[0].rate;
  for (const s of rules.slabs) if (bills >= s.from) rate = s.rate;
  return rate;
}

// How many bills one customer's (combined) purchase value counts for.
function billsForValue(rules, value) {
  let bills = 1;
  const paise = toPaise(value);
  for (const t of rules.big_bill_tiers) if (paise >= toPaise(t.amount)) bills = t.bills;
  return bills;
}

const norm = (s) => String(s == null ? '' : s).toUpperCase().replace(/\s+/g, '');

// Unique ID 1 — showroom code + Customer ID, e.g. CHK-001.
function uniqueId(row) {
  return `${norm(row.showroom_code)}-${norm(row.store_customer_id)}`;
}

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

// Unique ID 2 — showroom code + Customer ID + bill date + mobile, e.g. CHK-001-12Jan2026-9220595959.
function uniqueId2(row) {
  const d = row.bill_date;
  const day = d && /^\d{4}-\d{2}-\d{2}$/.test(d)
    ? `${d.slice(8, 10)}${MONTHS[Number(d.slice(5, 7)) - 1]}${d.slice(0, 4)}`
    : '';
  return `${uniqueId(row)}-${day}-${norm(row.customer_mobile)}`;
}

const dayNumber = (ymd) => (ymd && /^\d{4}-\d{2}-\d{2}$/.test(ymd)
  ? Math.round(Date.UTC(Number(ymd.slice(0, 4)), Number(ymd.slice(5, 7)) - 1, Number(ymd.slice(8, 10))) / 86400000)
  : null);

const time = (v) => (v instanceof Date ? v.getTime() : new Date(v).getTime());

// An entry's invoices as [{ key: 'INV101', paise }] — the number without spaces, upper-cased.
function invoiceLines(row) {
  const list = Array.isArray(row.invoices) ? row.invoices : [];
  return list
    .map((i) => ({ key: String((i && i.number) || '').replace(/\s+/g, '').toUpperCase(), paise: toPaise(i && i.amount) }))
    .filter((l) => l.key);
}

/**
 * Classify EVERY purchase entry of the workspace (all time).
 * rows: [{ id, agent_id, showroom_code, store_customer_id, customer_mobile, purchase_amount,
 *          bill_date 'YYYY-MM-DD', created_at, …anything else is passed through }]
 * Each returned entry carries: unique_id, unique_id_2, month (of its own bill date), status
 * ('counted' | 'split' | 'duplicate' | 'later_month'), counted_bills (0 unless counted), counted_value (the
 * combined value the bill count was decided on; counted only), counted_entry_id.
 *
 * The SAME invoice number entered again for the customer is a repeat entry, not a split part:
 * its amount is not added a second time (rows may carry `invoices: [{number, amount}]`).
 */
function classifyEntries(rows, rules) {
  const sorted = [...rows].sort((a, b) => (time(a.created_at) - time(b.created_at))
    || String(a.id).localeCompare(String(b.id)));
  const groups = new Map();
  for (const r of sorted) {
    const key = uniqueId(r);
    if (!groups.has(key)) groups.set(key, []);
    groups.get(key).push(r);
  }

  const out = [];
  for (const [key, list] of groups) {
    const kept = list[0];
    const keptDay = dayNumber(kept.bill_date);
    // The "first month" rule: the customer's first bill is in/after rules.month_rule_from, so
    // every bill of that calendar month is added in and a later month is not counted.
    const keptMonth = kept.bill_date ? String(kept.bill_date).slice(0, 7) : null;
    const monthRule = !!(rules.month_rule_from && keptMonth && keptMonth >= rules.month_rule_from);
    const isSplit = (r) => {
      if (monthRule) return !!r.bill_date && String(r.bill_date).slice(0, 7) === keptMonth;
      const d = dayNumber(r.bill_date);
      return keptDay != null && d != null && Math.abs(d - keptDay) <= rules.split_window_days;
    };
    const notCounted = monthRule ? 'later_month' : 'duplicate';
    // Invoice numbers already counted for this customer — a second entry of the same invoice
    // must not make the bill look bigger than it was.
    const seen = new Set(invoiceLines(kept).map((l) => l.key));
    let paise = toPaise(kept.purchase_amount);
    const statusOf = new Map();
    for (let i = 1; i < list.length; i += 1) {
      const r = list[i];
      if (!isSplit(r)) { statusOf.set(r, notCounted); continue; }
      const lines = invoiceLines(r);
      if (lines.length === 0) { paise += toPaise(r.purchase_amount); statusOf.set(r, 'split'); continue; }
      let fresh = 0;
      for (const l of lines) {
        if (seen.has(l.key)) continue;
        seen.add(l.key);
        paise += l.paise;
        fresh += 1;
      }
      statusOf.set(r, fresh > 0 ? 'split' : 'duplicate');
    }
    const value = paise / 100;
    const bills = billsForValue(rules, value);

    list.forEach((r, i) => {
      const counted = i === 0;
      out.push({
        ...r,
        purchase_amount: Number(r.purchase_amount) || 0,
        unique_id: key,
        unique_id_2: uniqueId2(r),
        month: r.bill_date ? r.bill_date.slice(0, 7) : null,
        status: counted ? 'counted' : statusOf.get(r),
        counted_bills: counted ? bills : 0,
        counted_value: counted ? value : null,
        counted_entry_id: kept.id,
        counted_bill_date: kept.bill_date || null,
      });
    });
  }
  return out;
}

/**
 * One month's incentive, per CRM user. A customer is credited to the person on the COUNTED entry,
 * in the month of that entry's bill date. `removed` (duplicates + split parts) is shown against
 * the person who entered them, in the month of their own bill date — information only.
 */
function summarizeMonth(entries, month, rules) {
  const byAgent = new Map();
  const slot = (e) => {
    const id = e.agent_id || null;
    if (!byAgent.has(id)) {
      byAgent.set(id, {
        agent_id: id,
        agent_name: e.agent_name || null,
        emp_code: e.emp_code || null,
        entries: 0, customers: 0, big_bills: 0, removed: 0, bills: 0, sale_paise: 0,
      });
    }
    return byAgent.get(id);
  };
  for (const e of entries) {
    if (e.month !== month) continue;
    const a = slot(e);
    a.entries += 1;
    if (e.status === 'counted') {
      a.customers += 1;
      a.bills += e.counted_bills;
      if (e.counted_bills > 1) a.big_bills += 1;
      a.sale_paise += toPaise(e.counted_value);
    } else {
      a.removed += 1;
    }
  }
  const agents = [...byAgent.values()].map((a) => {
    const rate = slabRate(rules, a.bills);
    const { sale_paise: salePaise, ...rest } = a;
    return { ...rest, sale_value: salePaise / 100, rate, amount: Math.round(a.bills * rate * 100) / 100 };
  }).sort((x, y) => (y.amount - x.amount) || String(x.agent_name || '').localeCompare(String(y.agent_name || '')));

  const totals = agents.reduce((t, a) => ({
    entries: t.entries + a.entries,
    customers: t.customers + a.customers,
    big_bills: t.big_bills + a.big_bills,
    removed: t.removed + a.removed,
    bills: t.bills + a.bills,
    amount: Math.round((t.amount + a.amount) * 100) / 100,
  }), { entries: 0, customers: 0, big_bills: 0, removed: 0, bills: 0, amount: 0 });

  return { agents, totals };
}

/**
 * One CRM user's own view of a month (21-Dec-2026, owner request: every CRM user sees their own
 * incentive). Takes the workspace-wide result — it has to be worked out workspace-wide, because
 * the duplicate rule looks at everybody's bills — and keeps only that person's row and entries.
 * Nothing about anyone else survives: not their totals, not their entries, and a duplicate does
 * not say whose bill it repeats unless it is the person's own.
 */
function scopeToAgent({ agents, entries }, agentId) {
  const mineAgents = agents.filter((a) => a.agent_id != null && a.agent_id === agentId);
  const a = mineAgents[0];
  const totals = a
    ? { entries: a.entries, customers: a.customers, big_bills: a.big_bills, removed: a.removed, bills: a.bills, amount: a.amount }
    : { entries: 0, customers: 0, big_bills: 0, removed: 0, bills: 0, amount: 0 };
  const mineEntries = entries
    .filter((e) => e.agent_id != null && e.agent_id === agentId)
    .map(({ counted_agent_id: countedAgentId, ...e }) => ({
      ...e,
      counted_agent_name: countedAgentId === agentId ? e.counted_agent_name : null,
    }));
  return { agents: mineAgents, totals, entries: mineEntries };
}

// ── Conversion report CSV — the old site's export, column for column ──────────────────────────
const CONVERSION_CSV_HEADERS = [
  'CRM Name', 'Emp Code', 'Lead Name', 'Mobile', 'Email', 'City', 'Source', 'Notes',
  'Converted To', 'Customer ID', 'ID Wala Mobile', 'Showroom Code',
  'Item Type', 'Kitty Group No', 'Kitty Acc No', 'Kitty Amount', 'Kitty Enrolment Date',
  'Invoice No', 'Purchase Amount', 'Bill Date',
  'Bill URL', 'Created At', 'Converted On',
];

// Formula-injection-safe, always-quoted cell (the house csvCell).
function csvCell(v) {
  let s = v == null ? '' : String(v);
  if (/^[=+\-@\t\r]/.test(s)) s = `'${s}`;
  return `"${s.replace(/"/g, '""')}"`;
}

// 2026-12-19 → 19-Dec-2026 (the app's date style); anything else is passed through.
function csvDate(ymd) {
  if (!ymd || !/^\d{4}-\d{2}-\d{2}/.test(ymd)) return ymd || '';
  return `${ymd.slice(8, 10)}-${MONTHS[Number(ymd.slice(5, 7)) - 1]}-${ymd.slice(0, 4)}`;
}

// +919811100055 → 9811100055 (so Excel keeps it as the number staff know); others lose only the '+'.
function csvMobile(e164) {
  const s = String(e164 || '').trim();
  if (/^\+91\d{10}$/.test(s)) return s.slice(3);
  return s.replace(/^\+/, '');
}

/**
 * records: one per conversion — { agent_name, emp_code, lead_name, phone, email, city, source,
 *   notes, conversion_type, store_customer_id, customer_mobile, showroom_code, kitty_entries,
 *   kitty_enrolment_date, invoices, bill_date, bill_url, lead_created_on, converted_on } with the
 *   dates as 'YYYY-MM-DD'. Like the old export: ONE LINE PER ITEM — each kitty (group/account)
 *   and each invoice gets its own line, repeating the lead's columns.
 */
function buildConversionCsv(records) {
  const lines = [CONVERSION_CSV_HEADERS.map(csvCell).join(',')];
  const money = (n) => (n == null || n === '' ? '' : String(Number(n)));
  for (const r of records) {
    const base = [
      r.agent_name || '', r.emp_code || '', r.lead_name || '', csvMobile(r.phone), r.email || '',
      r.city || '', r.source || '', r.notes || '',
      r.conversion_type || '', r.store_customer_id || '', r.customer_mobile || '', r.showroom_code || '',
    ];
    const tail = [r.bill_url || '', csvDate(r.lead_created_on), csvDate(r.converted_on)];
    const isKitty = r.conversion_type === 'kitty' || r.conversion_type === 'both';
    const isPurchase = r.conversion_type === 'purchase' || r.conversion_type === 'both';
    let emitted = false;
    if (isKitty) {
      for (const k of (r.kitty_entries && r.kitty_entries.length ? r.kitty_entries : [{}])) {
        lines.push([...base, 'Kitty', k.group_no || '', k.account_no || '', money(k.amount),
          csvDate(r.kitty_enrolment_date), '', '', '', ...tail].map(csvCell).join(','));
        emitted = true;
      }
    }
    if (isPurchase) {
      for (const inv of (r.invoices && r.invoices.length ? r.invoices : [{}])) {
        lines.push([...base, 'Purchase', '', '', '', '', inv.number || '', money(inv.amount),
          csvDate(r.bill_date), ...tail].map(csvCell).join(','));
        emitted = true;
      }
    }
    if (!emitted) lines.push([...base, '', '', '', '', '', '', '', '', ...tail].map(csvCell).join(','));
  }
  return `${lines.join('\n')}\n`;
}

module.exports = {
  DEFAULT_RULES,
  validateRules,
  rulesFromSettings,
  slabRate,
  billsForValue,
  uniqueId,
  uniqueId2,
  classifyEntries,
  summarizeMonth, scopeToAgent,
  CONVERSION_CSV_HEADERS,
  buildConversionCsv,
};
