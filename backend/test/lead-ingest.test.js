// ============================================================================
// Day-7 unit tests (apptask Day 7) — lead-ingest normalization + dedup.
// ============================================================================
// PURE tests — no DB, no network. `dedupCustomer` / `upsertCustomerByPhone` are
// driven by a tiny in-memory mock `db` (records calls, returns canned rows), and
// `classifyReengagement` takes an injectable `now`. So unlike test/sprint1.test.js
// (live Neon), this file is safe to run anywhere, anytime:
//
//   node --test test/lead-ingest.test.js
//
// Covers:
//   normalizePhone        §7.2 — IN default, separators, intl 00, STD leading-0,
//                                 Excel float/scientific artifacts, toll-free reject, junk → null
//   normalizeEmail        §7.2 — lowercase/trim; Gmail dot + "+tag" + googlemail alias collapse
//   classifyReengagement  §7.3 — the 24h / 30d / 180d window boundaries (+ null/garbage → reopen)
//   dedupCustomer         §7.3 — the 4 match tiers, tier precedence/short-circuit, and the guards
//   upsertCustomerByPhone §7.3 — required-phone guard + {customer,inserted} shape (xmax strip)
//                                 (the real ON CONFLICT race semantics are exercised live in a
//                                  later integration test; here we pin the JS contract)
// ============================================================================

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { normalizePhone, normalizeEmail } = require('../src/services/normalize');
const {
  dedupCustomer,
  classifyReengagement,
  upsertCustomerByPhone,
} = require('../src/services/dedup');

// ── tiny mock db ────────────────────────────────────────────────────────────
// `respond(sql, params) -> rows[]` decides what each query returns; every call is
// recorded so tests can assert short-circuit behaviour (how many queries ran).
function mockDb(respond) {
  const calls = [];
  return {
    calls,
    async query(sql, params) {
      calls.push({ sql, params });
      return { rows: respond(sql, params) || [] };
    },
  };
}

// ============================================================================
// normalizePhone (§7.2)
// ============================================================================
describe('normalizePhone (§7.2)', () => {
  const PASS = [
    // [input, e164, type, is_mobile, note]
    ['9876543210', '+919876543210', 'MOBILE', true, 'bare 10-digit IN mobile (default region)'],
    [9876543210, '+919876543210', 'MOBILE', true, 'numeric input (JSON/Excel may hand a Number)'],
    ['+919876543210', '+919876543210', 'MOBILE', true, 'already canonical E.164'],
    ['+91 98765 43210', '+919876543210', 'MOBILE', true, 'spaces'],
    ['+91-98765-43210', '+919876543210', 'MOBILE', true, 'dashes'],
    ['(+91) 98765-43210', '+919876543210', 'MOBILE', true, 'parens + mixed separators'],
    ['  +91 98765 43210  ', '+919876543210', 'MOBILE', true, 'leading/trailing whitespace trimmed'],
    ['tel:+919876543210', '+919876543210', 'MOBILE', true, 'tel: URI scheme stripped'],
    ['098765 43210', '+919876543210', 'MOBILE', true, 'Indian STD leading 0 stripped'],
    ['00919876543210', '+919876543210', 'MOBILE', true, 'intl 00 prefix → +'],
    ['9876543210.0', '+919876543210', 'MOBILE', true, 'Excel float artifact (.0) — the §7.2 bug fix'],
    ['9.87654321e9', '+919876543210', 'MOBILE', true, 'Excel scientific-notation artifact — bug fix'],
    ['08012345678', '+918012345678', 'MOBILE', true, 'leading 0 + 8-series mobile'],
    ['+91 80 1234 5678', '+918012345678', 'MOBILE', true, 'same number, grouped differently'],
    ['7012345678', '+917012345678', 'MOBILE', true, '7-series mobile'],
    ['01140841234', '+911140841234', 'FIXED_LINE', false, 'Delhi landline → is_mobile=false'],
    ['+1 415 555 2671', '+14155552671', 'FIXED_LINE_OR_MOBILE', true, 'US via explicit +1 (FIXED_LINE_OR_MOBILE ⇒ mobile)'],
  ];
  for (const [input, e164, type, mobile, note] of PASS) {
    it(`${note}: ${JSON.stringify(input)} → ${e164}`, () => {
      const r = normalizePhone(input);
      assert.ok(r, `expected a result for ${JSON.stringify(input)}`);
      assert.equal(r.e164, e164);
      assert.equal(r.type, type);
      assert.equal(r.is_mobile, mobile);
    });
  }

  const NULLS = [
    ['1800123456', 'IN toll-free (1800) rejected'],
    ['18001801234', 'valid IN toll-free rejected via TOLL_FREE type, not invalidity'],
    ['+18002752273', 'US toll-free (+1 800) rejected'],
    ['', 'empty string'],
    ['   ', 'whitespace only'],
    ['abc', 'no digits'],
    ['123', 'too short to be valid'],
    [null, 'null'],
    [undefined, 'undefined'],
  ];
  for (const [input, note] of NULLS) {
    it(`null: ${note}`, () => {
      assert.equal(normalizePhone(input), null);
    });
  }

  it('respects an explicit defaultRegion override (US)', () => {
    const r = normalizePhone('(415) 555-2671', 'US');
    assert.ok(r);
    assert.equal(r.e164, '+14155552671');
  });
});

// ============================================================================
// normalizeEmail (§7.2)
// ============================================================================
describe('normalizeEmail (§7.2)', () => {
  const CASES = [
    ['Jane.Doe+promo@googlemail.com', 'janedoe@gmail.com', 'googlemail alias + dots + "+tag" all collapsed'],
    ['jane.doe@googlemail.com', 'janedoe@gmail.com', 'googlemail → gmail.com + dot strip'],
    ['janedoe@gmail.com', 'janedoe@gmail.com', 'already canonical gmail'],
    ['J.Doe@GMAIL.com', 'jdoe@gmail.com', 'uppercase + dot strip'],
    ['a.b.c+x+y@gmail.com', 'abc@gmail.com', 'multiple dots + multiple +tags'],
    ['a@b.co', 'a@b.co', 'short non-gmail untouched (besides lowercase)'],
    ['foo+x@outlook.com', 'foo+x@outlook.com', 'non-gmail +tag preserved'],
    ['foo.bar@outlook.com', 'foo.bar@outlook.com', 'non-gmail dots preserved'],
    ['  X@Y.COM ', 'x@y.com', 'trim + lowercase'],
  ];
  for (const [input, expected, note] of CASES) {
    it(`${note}: ${JSON.stringify(input)} → ${expected}`, () => {
      assert.equal(normalizeEmail(input), expected);
    });
  }

  const NULLS = [
    ['notanemail', 'no @'],
    ['@nope.com', 'empty local part'],
    ['a@b', 'no TLD dot in domain'],
    ['+promo@gmail.com', 'gmail address that is ALL tag → empty local → null'],
    ['', 'empty string'],
    [null, 'null'],
    [undefined, 'undefined'],
  ];
  for (const [input, note] of NULLS) {
    it(`null: ${note}`, () => {
      assert.equal(normalizeEmail(input), null);
    });
  }
});

// ============================================================================
// classifyReengagement (§7.3) — pure window boundaries
// ============================================================================
describe('classifyReengagement (§7.3)', () => {
  const NOW = new Date('2026-05-29T12:00:00Z');
  const H = 60 * 60 * 1000;
  const D = 24 * H;
  const ago = (ms) => new Date(NOW.getTime() - ms);

  it('1h ago → new_touch (appendSourceOnly, ageMs exact)', () => {
    const r = classifyReengagement(ago(H), NOW);
    assert.equal(r.window, 'new_touch');
    assert.equal(r.appendSourceOnly, true);
    assert.equal(r.ageMs, H);
  });
  it('just under 24h → new_touch', () => {
    assert.equal(classifyReengagement(ago(D - 1000), NOW).window, 'new_touch');
  });
  it('exactly 24h → reengage (lower bound is inclusive of the NEXT window)', () => {
    const r = classifyReengagement(ago(D), NOW);
    assert.equal(r.window, 'reengage');
    assert.equal(r.appendSourceOnly, false);
  });
  it('25h → reengage', () => {
    assert.equal(classifyReengagement(ago(25 * H), NOW).window, 'reengage');
  });
  it('just under 30d → reengage', () => {
    assert.equal(classifyReengagement(ago(30 * D - 1000), NOW).window, 'reengage');
  });
  it('exactly 30d → reengage_dormant', () => {
    assert.equal(classifyReengagement(ago(30 * D), NOW).window, 'reengage_dormant');
  });
  it('100d → reengage_dormant', () => {
    assert.equal(classifyReengagement(ago(100 * D), NOW).window, 'reengage_dormant');
  });
  it('just under 180d → reengage_dormant', () => {
    assert.equal(classifyReengagement(ago(180 * D - 1000), NOW).window, 'reengage_dormant');
  });
  it('exactly 180d → reopen', () => {
    assert.equal(classifyReengagement(ago(180 * D), NOW).window, 'reopen');
  });
  it('200d → reopen', () => {
    assert.equal(classifyReengagement(ago(200 * D), NOW).window, 'reopen');
  });
  it('null last-engaged → reopen (treat as long-dormant), ageMs null', () => {
    const r = classifyReengagement(null, NOW);
    assert.equal(r.window, 'reopen');
    assert.equal(r.ageMs, null);
    assert.equal(r.appendSourceOnly, false);
  });
  it('unparseable date → reopen, ageMs null', () => {
    const r = classifyReengagement('not-a-date', NOW);
    assert.equal(r.window, 'reopen');
    assert.equal(r.ageMs, null);
  });
  it('accepts a numeric epoch timestamp', () => {
    const r = classifyReengagement(NOW.getTime() - 2 * H, NOW);
    assert.equal(r.window, 'new_touch');
    assert.equal(r.ageMs, 2 * H);
  });
  it('accepts an ISO string', () => {
    const r = classifyReengagement(ago(3 * H).toISOString(), NOW);
    assert.equal(r.window, 'new_touch');
  });
});

// ============================================================================
// dedupCustomer (§7.3) — tiers, precedence, guards (mock db)
// ============================================================================
describe('dedupCustomer (§7.3)', () => {
  // SQL fingerprints that uniquely identify each tier's query.
  const isPhone = (sql) => sql.includes('phone_e164 = $2');
  const isEmail = (sql) => sql.includes('email_normalized = $2');
  const isNameSim = (sql) => sql.includes('similarity(name, $2) >= $4');
  const isNameExact = (sql) => sql.includes('lower(name) = lower($2)');

  it('Tier 1 (hard): exact phone → auto_merge/exact_phone', async () => {
    const db = mockDb((sql) => (isPhone(sql) ? [{ id: 'c1', name: 'Asha' }] : []));
    const r = await dedupCustomer(db, {
      tenantId: 't1', phoneE164: '+919876543210', name: 'Asha', city: 'Pune',
    });
    assert.deepEqual(
      { tier: r.tier, level: r.level, action: r.action, reason: r.reason, id: r.customer.id },
      { tier: 1, level: 'hard', action: 'auto_merge', reason: 'exact_phone', id: 'c1' }
    );
  });

  it('Tier 2 (strong): same email + fuzzy name ≥ 0.85 → auto_merge/email_plus_name', async () => {
    const db = mockDb((sql) =>
      isEmail(sql) ? [{ id: 'c2', name: 'Rahul Verma', name_sim: 0.91 }] : []);
    const r = await dedupCustomer(db, {
      tenantId: 't1', emailNormalized: 'rahul@x.com', name: 'Rahul Verma', city: 'Delhi',
    });
    assert.deepEqual(
      { tier: r.tier, level: r.level, action: r.action, reason: r.reason },
      { tier: 2, level: 'strong', action: 'auto_merge', reason: 'email_plus_name' }
    );
  });

  it('Tier 3 (soft): same email but weak name (< 0.85) → review/email_only', async () => {
    const db = mockDb((sql) =>
      isEmail(sql) ? [{ id: 'c3', name: 'Totally Different', name_sim: 0.10 }] : []);
    const r = await dedupCustomer(db, {
      tenantId: 't1', emailNormalized: 'rahul@x.com', name: 'Rahul Verma', city: 'Delhi',
    });
    assert.deepEqual(
      { tier: r.tier, level: r.level, action: r.action, reason: r.reason },
      { tier: 3, level: 'soft', action: 'review', reason: 'email_only' }
    );
  });

  it('Tier 3 (soft): same email + no incoming name → email_only (never "strong")', async () => {
    const db = mockDb((sql) =>
      isEmail(sql) ? [{ id: 'c3b', name: 'Whoever', name_sim: 0.99 }] : []);
    const r = await dedupCustomer(db, { tenantId: 't1', emailNormalized: 'rahul@x.com', name: null });
    assert.equal(r.tier, 3);
    assert.equal(r.reason, 'email_only');
  });

  it('Tier 3 (soft, alt): fuzzy name ≥ 0.92 + same city → review/name_city_092', async () => {
    const db = mockDb((sql) =>
      isNameSim(sql) ? [{ id: 'c4', name: 'Sunil Kumr', name_sim: 0.93 }] : []);
    const r = await dedupCustomer(db, { tenantId: 't1', name: 'Sunil Kumar', city: 'Jaipur' });
    assert.deepEqual(
      { tier: r.tier, level: r.level, action: r.action, reason: r.reason },
      { tier: 3, level: 'soft', action: 'review', reason: 'name_city_092' }
    );
  });

  it('Tier 4 (weak): exact name + city, no contact match → warn_similar/name_city', async () => {
    const db = mockDb((sql) => (isNameExact(sql) ? [{ id: 'c5', name: 'meena' }] : []));
    const r = await dedupCustomer(db, { tenantId: 't1', name: 'Meena', city: 'Pune' });
    assert.deepEqual(
      { tier: r.tier, level: r.level, action: r.action, reason: r.reason },
      { tier: 4, level: 'weak', action: 'warn_similar', reason: 'name_city' }
    );
  });

  it('no match anywhere → null', async () => {
    const db = mockDb(() => []);
    const r = await dedupCustomer(db, {
      tenantId: 't1', phoneE164: '+910000000000', emailNormalized: 'x@y.com', name: 'Nobody', city: 'Nowhere',
    });
    assert.equal(r, null);
  });

  it('precedence: phone wins over everything AND short-circuits (1 query only)', async () => {
    const db = mockDb(() => [{ id: 'cWIN', name: 'X', name_sim: 0.99 }]); // every query "matches"
    const r = await dedupCustomer(db, {
      tenantId: 't1', phoneE164: '+919876543210', emailNormalized: 'x@y.com', name: 'X', city: 'Y',
    });
    assert.equal(r.tier, 1);
    assert.equal(db.calls.length, 1);
  });

  it('guard: name without city issues NO name/city queries → null', async () => {
    const db = mockDb(() => [{ id: 'z' }]); // would match if a query ran
    const r = await dedupCustomer(db, { tenantId: 't1', name: 'OnlyName' }); // no phone/email/city
    assert.equal(r, null);
    assert.equal(db.calls.length, 0);
  });

  it('leads every query with tenant_id ($1) for RLS + index alignment', async () => {
    const db = mockDb((sql) => (isPhone(sql) ? [{ id: 'c1' }] : []));
    await dedupCustomer(db, { tenantId: 't-abc', phoneE164: '+919876543210' });
    assert.equal(db.calls[0].params[0], 't-abc');
    assert.match(db.calls[0].sql, /tenant_id = \$1/);
  });
});

// ============================================================================
// upsertCustomerByPhone (§7.3) — guard + return shape (mock db)
// ============================================================================
describe('upsertCustomerByPhone (§7.3)', () => {
  it('throws when phoneE164 is missing (no unique key to conflict on)', async () => {
    const db = mockDb(() => []);
    await assert.rejects(
      () => upsertCustomerByPhone(db, { tenantId: 't1', name: 'X' }),
      /phoneE164 is required/
    );
    assert.equal(db.calls.length, 0); // guard fires before any query
  });

  it('INSERT path: inserted=true, "inserted" stripped from customer, ON CONFLICT present', async () => {
    let seenSql = '';
    const db = mockDb((sql) => {
      seenSql = sql;
      return [{ id: 'new1', name: 'X', phone_e164: '+919876543210', inserted: true }];
    });
    const { customer, inserted } = await upsertCustomerByPhone(db, {
      tenantId: 't1', name: 'X', phoneE164: '+919876543210',
    });
    assert.equal(inserted, true);
    assert.equal(customer.id, 'new1');
    assert.equal('inserted' in customer, false); // the xmax flag must not leak into the returned row
    assert.match(seenSql, /INSERT INTO anvatrix\.customers/);
    assert.match(seenSql, /ON CONFLICT \(tenant_id, phone_e164\)/);
    assert.match(seenSql, /WHERE phone_e164 IS NOT NULL AND deleted_at IS NULL/); // partial-index predicate repeated
  });

  it('CONFLICT path: inserted=false (existing row "touched")', async () => {
    const db = mockDb(() => [{ id: 'exist1', name: 'X', inserted: false }]);
    const { customer, inserted } = await upsertCustomerByPhone(db, {
      tenantId: 't1', name: 'X', phoneE164: '+919876543210',
    });
    assert.equal(inserted, false);
    assert.equal(customer.id, 'exist1');
    assert.equal('inserted' in customer, false);
  });
});
