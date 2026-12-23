// ============================================================================
// ERP bill → CRM lead: the decision (23-Dec-2026, owner request). No database here.
// ============================================================================
// A bill made in the showroom is put on a CRM person's account automatically — nobody types it
// in — but only when ALL of this holds (the owner's rules, in the owner's order):
//
//   1. It is a real sale: sale lines, value above the minimum, not fully returned.
//   2. The bill's customer has a mobile that belongs to a lead in the CRM.
//   3. The CRM person who holds that lead SPOKE to that number (talk time above zero) on or
//      before the bill's date. Any time before counts, unless the rules set a day limit.
//   4. The customer is NEW: no purchase in the ERP before that first conversation.
//   5. The bill is in the month of the customer's FIRST purchase. Every bill of that month is
//      put on the account (the incentive adds them up); later months are not.
//
// Every bill gets one of the statuses below, so the admin list can say WHY a bill is not on
// anybody's account.
// ============================================================================

const STATUS = Object.freeze({
  CREDITED: 'credited',
  NOT_A_SALE: 'not_a_sale',
  NO_CUSTOMER: 'no_customer',
  NO_LEAD: 'no_lead',
  NO_CALL: 'no_call',
  OLD_CUSTOMER: 'old_customer',
  LATER_MONTH: 'later_month',
});

const YMD_RE = /^\d{4}-\d{2}-\d{2}$/;

const dayNumber = (ymd) => (ymd && YMD_RE.test(ymd)
  ? Math.round(Date.UTC(Number(ymd.slice(0, 4)), Number(ymd.slice(5, 7)) - 1, Number(ymd.slice(8, 10))) / 86400000)
  : null);

// A number nobody can be told apart by: fewer than ten digits, not an Indian mobile, one digit
// repeated (9999999999), or a number the ERP has on MANY customers (the showroom's own phone,
// typed in when the customer gave none). `sharedBy` = how many ERP customers carry it.
const MAX_CUSTOMERS_PER_MOBILE = 4;
function isUsableMobile(mobile, sharedBy = 1) {
  if (!/^[6-9][0-9]{9}$/.test(String(mobile || ''))) return false;
  if (/^(\d)\1{9}$/.test(mobile)) return false;
  return sharedBy <= MAX_CUSTOMERS_PER_MOBILE;
}

/**
 * bill: { bill_date 'YYYY-MM-DD', net_amount, is_sale, is_fully_returned, erp_customer_key, mobile10 }
 * ctx:
 *   mobileUsable       false when the bill's mobile cannot identify anybody
 *   lead               null | { id, assigned_agent_id, created_date 'YYYY-MM-DD' }
 *   callDates          the days ('YYYY-MM-DD', the company's own calendar) on which the lead's
 *                      CRM person had a connected call with that number
 *   firstPurchaseDate  the customer's first real purchase in all ERP history (same mobile or
 *                      same Customer ID), or null when this bill is the first thing known
 * rules: { call_rule: { enabled, max_days }, min_bill_amount }
 * → { status, since?: the day the customer became this person's (first conversation) }
 */
function decideBill(bill, ctx, rules) {
  const net = Number(bill.net_amount) || 0;
  const min = Number(rules && rules.min_bill_amount) || 0;
  if (!bill.is_sale || bill.is_fully_returned || !(net > min) || !(net > 0)) return { status: STATUS.NOT_A_SALE };
  if (!bill.erp_customer_key || !bill.mobile10 || ctx.mobileUsable === false) return { status: STATUS.NO_CUSTOMER };

  const { lead } = ctx;
  if (!lead) return { status: STATUS.NO_LEAD };
  const billDay = dayNumber(bill.bill_date);
  if (billDay == null) return { status: STATUS.NOT_A_SALE };

  const callRule = (rules && rules.call_rule) || { enabled: true, max_days: 0 };
  const calls = (ctx.callDates || []).filter((d) => dayNumber(d) != null).sort();
  let since;
  if (callRule.enabled !== false) {
    if (!lead.assigned_agent_id) return { status: STATUS.NO_CALL };
    const before = calls.filter((d) => dayNumber(d) <= billDay);
    if (before.length === 0) return { status: STATUS.NO_CALL };
    const maxDays = Number(callRule.max_days) || 0;
    if (maxDays > 0 && billDay - dayNumber(before[before.length - 1]) > maxDays) return { status: STATUS.NO_CALL };
    [since] = before;
  } else {
    // No call condition: the customer is this person's from the first conversation if there was
    // one, otherwise from the day the lead came in.
    since = calls.length > 0 && dayNumber(calls[0]) <= billDay ? calls[0] : lead.created_date;
    if (!since || dayNumber(since) > billDay) return { status: STATUS.NO_LEAD };
  }

  const first = ctx.firstPurchaseDate && dayNumber(ctx.firstPurchaseDate) <= billDay
    ? ctx.firstPurchaseDate
    : bill.bill_date;
  if (dayNumber(first) < dayNumber(since)) return { status: STATUS.OLD_CUSTOMER, since };
  if (first.slice(0, 7) !== bill.bill_date.slice(0, 7)) return { status: STATUS.LATER_MONTH, since };
  return { status: STATUS.CREDITED, since };
}

// Several leads can carry the same number. The bill goes to the first one (oldest lead first)
// whose person qualifies; otherwise the answer for the oldest lead is the reason shown.
function pickLead(bill, candidates, rules) {
  let fallback = null;
  for (const c of candidates) {
    const decision = decideBill(bill, c, rules);
    if (decision.status === STATUS.CREDITED) return { ...decision, lead: c.lead };
    if (!fallback) fallback = { ...decision, lead: c.lead };
  }
  return fallback || { ...decideBill(bill, { lead: null }, rules), lead: null };
}

module.exports = { STATUS, MAX_CUSTOMERS_PER_MOBILE, isUsableMobile, decideBill, pickLead, dayNumber };
