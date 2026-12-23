// ============================================================================
// CRM-Lite calling (23-Dec-2026) — the parts with no database.
// ============================================================================

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { distribute, celebrationDays, DUTIES, DUTY_OF, KINDS, OUTCOMES } = require('../src/services/callingTasks');
const { detailText, windowClause } = require('../src/routes/calling')._test;

const ids = (n, p = 't') => Array.from({ length: n }, (_, i) => `${p}${i + 1}`);
const tally = (plan) => plan.reduce((m, p) => ({ ...m, [p.userId]: (m[p.userId] || 0) + 1 }), {});

describe('distribute — calls are shared out equally', () => {
  it('30 calls, 3 people → 10 each', () => {
    assert.deepEqual(tally(distribute(ids(30), ['a', 'b', 'c'])), { a: 10, b: 10, c: 10 });
  });
  it('31 calls → nobody gets more than one extra', () => {
    const t = tally(distribute(ids(31), ['a', 'b', 'c']));
    assert.deepEqual(Object.values(t).sort(), [10, 10, 11]);
  });
  it('the most urgent calls (first in the list) are spread, not all given to one person', () => {
    const plan = distribute(ids(6), ['a', 'b', 'c']);
    assert.deepEqual(plan.map((p) => p.userId), ['a', 'b', 'c', 'a', 'b', 'c']);
  });
  it('somebody who already has calls gets fewer new ones, until everyone is level', () => {
    const t = tally(distribute(ids(10), ['a', 'b'], new Map([['a', 6]])));
    assert.deepEqual(t, { a: 2, b: 8 }); // a: 6 + 2 = 8, b: 0 + 8 = 8
  });
  it('a person who joined today catches up before anybody else gets more', () => {
    const plan = distribute(ids(3), ['old', 'new'], new Map([['old', 5]]));
    assert.deepEqual(plan.map((p) => p.userId), ['new', 'new', 'new']);
  });
  it('one person → everything; nobody holds the duty → nothing is given', () => {
    assert.deepEqual(tally(distribute(ids(4), ['a'])), { a: 4 });
    assert.deepEqual(distribute(ids(4), []), []);
    assert.deepEqual(distribute([], ['a']), []);
  });
  it('every call is given exactly once', () => {
    const plan = distribute(ids(17), ['a', 'b', 'c', 'd']);
    assert.deepEqual(plan.map((p) => p.id), ids(17));
  });
});

describe('celebrationDays — whose day is it', () => {
  it('an ordinary day is just that day', () => {
    assert.deepEqual(celebrationDays('2026-12-23'), [[12, 23]]);
  });
  it('28-Feb in a year without a 29th also wishes the 29-Feb birthdays', () => {
    assert.deepEqual(celebrationDays('2027-02-28'), [[2, 28], [2, 29]]);
    assert.deepEqual(celebrationDays('2028-02-28'), [[2, 28]], '2028 has a 29th');
    assert.deepEqual(celebrationDays('2028-02-29'), [[2, 29]]);
  });
});

describe('duties and kinds', () => {
  it('three duties cover the four kinds of call; one person wishes birthdays AND anniversaries', () => {
    assert.deepEqual(Object.keys(DUTIES), ['thank_you', 'celebration', 'kitty']);
    assert.deepEqual(DUTIES.celebration, ['birthday', 'anniversary']);
    assert.deepEqual([...new Set(Object.values(DUTIES).flat())].sort(), [...KINDS].sort());
    for (const k of KINDS) assert.ok(DUTIES[DUTY_OF[k]].includes(k));
  });
  it('the results a caller can record', () => {
    assert.deepEqual(OUTCOMES, ['spoke', 'wished', 'will_pay', 'paid', 'no_answer', 'call_back', 'wrong_number', 'not_interested']);
  });
});

describe('the list window and the CSV reason text', () => {
  it('kitty runs by month; the others show today plus the last six days still not called', () => {
    assert.match(windowClause('kitty', '$3'), /LIKE 'kt:' \|\| left\(\$3::text, 7\)/);
    assert.match(windowClause('thank_you', '$3'), /t\.due_date = \$3::date/);
    assert.match(windowClause('celebration', '$3'), /\$3::date - 6/);
  });
  it('says why the customer is being called', () => {
    assert.equal(detailText('thank_you', { amount: 85000.4, bill_date: '2026-12-22', bills: [{ number: '801' }, { number: '802' }] }),
      'Bought for 85000 on 2026-12-22 (bill 801 + 802)');
    assert.equal(detailText('kitty', { accounts: [{ scheme: 'YGS 8', account: 'A-1', pending: 2 }, { scheme: 'YGS 12', account: 'B-9', pending: 1 }] }),
      'YGS 8 A-1: 2 pending; YGS 12 B-9: 1 pending');
    assert.equal(detailText('birthday', { names: ['Ritu Anand'] }), 'Ritu Anand');
    assert.equal(detailText('anniversary', null), '');
  });
});
