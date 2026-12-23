// ============================================================================
// ERP bill → CRM lead: the decision (23-Dec-2026) — unit tests, no database.
// ============================================================================
// The owner's rules, one test each: a showroom bill is put on a CRM person's account only when
// it is a real sale, the customer's number is that person's lead, they SPOKE before the bill,
// the customer never bought before that conversation, and the bill is in the customer's first
// month of buying.

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { STATUS, isUsableMobile, decideBill, pickLead } = require('../src/services/erpBillMatch');
const { rulesFromSettings } = require('../src/services/incentives');

const RULES = rulesFromSettings(null);
const bill = (over = {}) => ({
  bill_date: '2027-01-12', net_amount: 85000, is_sale: true, is_fully_returned: false,
  erp_customer_key: '11/5001', mobile10: '9711100001', ...over,
});
const lead = (over = {}) => ({ id: 'lead-1', assigned_agent_id: 'riya', created_date: '2027-01-01', ...over });
const ctx = (over = {}) => ({ lead: lead(), callDates: ['2027-01-10'], firstPurchaseDate: '2027-01-12', mobileUsable: true, ...over });
const status = (b, c, r = RULES) => decideBill(b, c, r).status;

describe('decideBill — the happy path', () => {
  it('spoke two days before, first ever purchase → credited', () => {
    const d = decideBill(bill(), ctx(), RULES);
    assert.equal(d.status, STATUS.CREDITED);
    assert.equal(d.since, '2027-01-10', 'the customer is theirs from the first conversation');
  });

  it('spoke the SAME day as the bill → credited (called in the morning, bought in the evening)', () => {
    assert.equal(status(bill(), ctx({ callDates: ['2027-01-12'] })), STATUS.CREDITED);
  });

  it('spoke months before — "any time before" counts', () => {
    assert.equal(status(bill(), ctx({ callDates: ['2026-03-02'] })), STATUS.CREDITED);
  });

  it('a second bill in the same first month is credited too (the incentive adds them up)', () => {
    assert.equal(status(bill({ bill_date: '2027-01-29' }), ctx()), STATUS.CREDITED);
  });
});

describe('decideBill — not a real sale', () => {
  it('an advance / booking (no sale lines) is not a purchase', () => {
    assert.equal(status(bill({ is_sale: false }), ctx()), STATUS.NOT_A_SALE);
  });
  it('value zero or below → no', () => {
    assert.equal(status(bill({ net_amount: 0 }), ctx()), STATUS.NOT_A_SALE);
    assert.equal(status(bill({ net_amount: -500 }), ctx()), STATUS.NOT_A_SALE);
    assert.equal(status(bill({ net_amount: '0.00' }), ctx()), STATUS.NOT_A_SALE);
  });
  it('returned in full → no', () => {
    assert.equal(status(bill({ is_fully_returned: true }), ctx()), STATUS.NOT_A_SALE);
  });
  it('the admin\'s minimum bill amount: at or below it → no, above it → yes', () => {
    const r = { ...RULES, min_bill_amount: 5000 };
    assert.equal(status(bill({ net_amount: 5000 }), ctx(), r), STATUS.NOT_A_SALE);
    assert.equal(status(bill({ net_amount: 5000.01 }), ctx(), r), STATUS.CREDITED);
  });
});

describe('decideBill — nobody to match', () => {
  it('no customer on the bill, or no mobile → no_customer', () => {
    assert.equal(status(bill({ erp_customer_key: null }), ctx()), STATUS.NO_CUSTOMER);
    assert.equal(status(bill({ mobile10: null }), ctx()), STATUS.NO_CUSTOMER);
  });
  it('a number that cannot identify anybody (showroom\'s own phone) → no_customer', () => {
    assert.equal(status(bill(), ctx({ mobileUsable: false })), STATUS.NO_CUSTOMER);
  });
  it('the number is nobody\'s lead → no_lead', () => {
    assert.equal(status(bill(), ctx({ lead: null })), STATUS.NO_LEAD);
  });
});

describe('decideBill — the call condition', () => {
  it('never spoke → no_call', () => {
    assert.equal(status(bill(), ctx({ callDates: [] })), STATUS.NO_CALL);
  });
  it('spoke only AFTER the bill → no_call', () => {
    assert.equal(status(bill(), ctx({ callDates: ['2027-01-13', '2027-01-20'] })), STATUS.NO_CALL);
  });
  it('the lead has no owner → nobody can have spoken → no_call', () => {
    assert.equal(status(bill(), ctx({ lead: lead({ assigned_agent_id: null }) })), STATUS.NO_CALL);
  });
  it('a day limit set by the admin: last conversation 30 days before, limit 15 → no; limit 45 → yes', () => {
    const c = ctx({ callDates: ['2026-12-13'] });
    assert.equal(status(bill(), c, { ...RULES, call_rule: { enabled: true, max_days: 15 } }), STATUS.NO_CALL);
    assert.equal(status(bill(), c, { ...RULES, call_rule: { enabled: true, max_days: 45 } }), STATUS.CREDITED);
    assert.equal(status(bill(), c, { ...RULES, call_rule: { enabled: true, max_days: 30 } }), STATUS.CREDITED, 'exactly on the limit counts');
  });
  it('the limit looks at the LAST conversation before the bill, not the first', () => {
    const c = ctx({ callDates: ['2026-06-01', '2027-01-05'], firstPurchaseDate: '2027-01-12' });
    assert.equal(status(bill(), c, { ...RULES, call_rule: { enabled: true, max_days: 10 } }), STATUS.CREDITED);
  });
  it('condition switched off: no call needed, the lead only has to exist before the bill', () => {
    const off = { ...RULES, call_rule: { enabled: false, max_days: 0 } };
    assert.equal(status(bill(), ctx({ callDates: [] }), off), STATUS.CREDITED);
    assert.equal(status(bill(), ctx({ callDates: [], lead: lead({ created_date: '2027-01-20' }) }), off), STATUS.NO_LEAD,
      'a lead made after the bill did not bring the customer in');
  });
});

describe('decideBill — only NEW customers, only their first month', () => {
  it('bought before the first conversation → old customer', () => {
    const d = decideBill(bill(), ctx({ firstPurchaseDate: '2026-05-20' }), RULES);
    assert.equal(d.status, STATUS.OLD_CUSTOMER);
  });
  it('bought the day BEFORE the first conversation → old; the same day → new', () => {
    assert.equal(status(bill(), ctx({ callDates: ['2027-01-10'], firstPurchaseDate: '2027-01-09' })), STATUS.OLD_CUSTOMER);
    assert.equal(status(bill(), ctx({ callDates: ['2027-01-10'], firstPurchaseDate: '2027-01-10' })), STATUS.CREDITED);
  });
  it('first bought last month (after the conversation), buys again now → later month, not credited', () => {
    const c = ctx({ callDates: ['2026-11-28'], firstPurchaseDate: '2026-12-15' });
    assert.equal(status(bill(), c), STATUS.LATER_MONTH);
  });
  it('31-Jan first purchase, 1-Feb bill → later month', () => {
    const c = ctx({ callDates: ['2027-01-30'], firstPurchaseDate: '2027-01-31' });
    assert.equal(status(bill({ bill_date: '2027-02-01' }), c), STATUS.LATER_MONTH);
  });
  it('first purchase unknown yet (this bill is the first thing the ERP shows) → this bill is the first', () => {
    assert.equal(status(bill(), ctx({ firstPurchaseDate: null })), STATUS.CREDITED);
  });
});

describe('pickLead — several leads on one number', () => {
  it('goes to the lead whose person qualifies, not simply the oldest lead', () => {
    const karan = { lead: lead({ id: 'lead-k', assigned_agent_id: 'karan' }), callDates: [], firstPurchaseDate: '2027-01-12', mobileUsable: true };
    const riya = ctx();
    const d = pickLead(bill(), [karan, riya], RULES);
    assert.equal(d.status, STATUS.CREDITED);
    assert.equal(d.lead.id, 'lead-1');
  });
  it('nobody qualifies → the oldest lead and its reason are shown', () => {
    const a = { lead: lead({ id: 'lead-a' }), callDates: [], firstPurchaseDate: null, mobileUsable: true };
    const b = { lead: lead({ id: 'lead-b' }), callDates: ['2027-01-10'], firstPurchaseDate: '2026-01-01', mobileUsable: true };
    const d = pickLead(bill(), [a, b], RULES);
    assert.deepEqual([d.status, d.lead.id], [STATUS.NO_CALL, 'lead-a']);
  });
  it('no leads at all → no_lead', () => {
    assert.equal(pickLead(bill(), [], RULES).status, STATUS.NO_LEAD);
  });
});

describe('isUsableMobile', () => {
  it('ten digits starting 6–9, not one digit repeated', () => {
    assert.equal(isUsableMobile('9711100001'), true);
    assert.equal(isUsableMobile('6000000001'), true);
    for (const bad of ['', null, '971110000', '97111000011', '5711100001', '9999999999', '0000000000', 'abcdefghij']) {
      assert.equal(isUsableMobile(bad), false, String(bad));
    }
  });
  it('a number sitting on many ERP customers is the showroom\'s, not a person\'s', () => {
    assert.equal(isUsableMobile('9876500000', 4), true);
    assert.equal(isUsableMobile('9876500000', 5), false);
    assert.equal(isUsableMobile('9876500000', 1966), false);
  });
});
