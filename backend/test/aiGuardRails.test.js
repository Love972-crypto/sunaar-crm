'use strict';
// ============================================================================
// The rules that decide whether a customer gets an answer, a second answer, or none — and whether
// they are opted out of WhatsApp for good. Every case here is one a live customer actually hits, and
// each was wrong until the 23-Aug-2026 chatbot review. Pure functions only: no database, no network,
// so these run in milliseconds and can never be skipped for a missing migration.
// ============================================================================
const { test } = require('node:test');
const assert = require('node:assert/strict');

const aiAgents = require('../src/services/aiAgents');
const sweeper = require('../src/jobs/aiReplySweeper');
const pricing = require('../src/services/llm/pricing');
const { neverSent } = require('../src/services/netErrors');

// ---- opt-out: two tiers, because one of them is irreversible ------------------------------------
test('a tapped opt-out button counts; an ambiguous sentence never withdraws consent', () => {
  // Meta's own marketing opt-out button. The label arrives as the message text.
  assert.equal(aiAgents.detectStopInbound('button', 'Stop promotions'), true);
  assert.equal(aiAgents.detectStopOptOut('button', 'Stop promotions'), true);
  assert.equal(aiAgents.detectStopOptOut('button', 'Not interested'), true);
  // A button that is not an opt-out must not stop anything.
  assert.equal(aiAgents.detectStopInbound('button', 'Yes, tell me more'), false);
  assert.equal(aiAgents.detectStopOptOut('button', 'Yes, tell me more'), false);

  // Typed: the unambiguous words withdraw consent.
  for (const word of ['STOP', 'stop', 'unsubscribe', 'opt out', 'stop messaging me']) {
    assert.equal(aiAgents.detectStopOptOut('text', word), true, word);
  }
  // …and the ambiguous ones only pause the conversation. A gym member typing "cancel subscription"
  // means their membership, not our messages, and being suppressed survives a re-import.
  for (const phrase of ['cancel subscription', 'band karo', 'mat bhejo', 'cancel alerts']) {
    assert.equal(aiAgents.detectStopInbound('text', phrase), true, phrase);
    assert.equal(aiAgents.detectStopOptOut('text', phrase), false, phrase);
  }
  // Ordinary sentences are neither.
  for (const phrase of ['stop by the shop at 5', 'what is the price', 'do you have gold chains']) {
    assert.equal(aiAgents.detectStopInbound('text', phrase), false, phrase);
  }
});

// ---- handoff keywords: a whole word, not a substring --------------------------------------------
test('a handoff keyword matches whole words only', () => {
  assert.equal(aiAgents.detectHandoffKeyword('do you sell agents?', ['agent']), false);
  assert.equal(aiAgents.detectHandoffKeyword('this is urgent', ['agent']), false);
  assert.equal(aiAgents.detectHandoffKeyword('can i talk to an agent', ['agent']), true);
  assert.equal(aiAgents.detectHandoffKeyword('agent', ['agent']), true);
  // Unicode: a Hindi keyword behaves the same way.
  assert.equal(aiAgents.detectHandoffKeyword('kya insaan se baat ho sakti', ['insaan']), true);
  assert.equal(aiAgents.detectHandoffKeyword('mujhe human se baat karni hai', ['human se baat']), true);
  // A keyword that cannot compile as a regex still works, rather than silently never matching.
  assert.equal(aiAgents.detectHandoffKeyword('call me (please)', ['(please)']), true);
});

// ---- handover off means off ---------------------------------------------------------------------
test('handover switched off removes the token AND the promise of a person', () => {
  const base = { business_name: 'Zeta', tone: 'friendly', language: 'auto' };
  const on = aiAgents.buildSystemParts({ ...base, handoff_enabled: true }, { channel: 'whatsapp' }).stable;
  const off = aiAgents.buildSystemParts({ ...base, handoff_enabled: false }, { channel: 'whatsapp' }).stable;
  assert.ok(on.includes(aiAgents.HANDOFF_TOKEN));
  assert.ok(!off.includes(aiAgents.HANDOFF_TOKEN));
  assert.ok(!/offer a human/.test(off), 'it must not promise a person in prose either');
});

// ---- waiting vs giving up -----------------------------------------------------------------------
test('a block that will lift makes the job wait; a verdict ends it', () => {
  for (const reason of ['human_replied', 'human_active', 'awaiting_human', 'cooldown', 'daily_reply_cap',
    'blocked:connection_not_ready', 'budget:monthly_cost']) {
    assert.equal(sweeper.isDeferrable(reason), true, reason);
  }
  for (const reason of ['no_agent', 'no_customer', 'stop_keyword', 'paused_by_admin', 'customer_stop',
    'empty_reply', 'blocked:messaging_window_closed', 'superseded']) {
    assert.equal(sweeper.isDeferrable(reason), false, reason);
  }
});

test('each wait is timed to the block that caused it', () => {
  const agent = { reply_cooldown_seconds: 90 };
  const now = Date.now();
  // A pause carries its own resume time — wait exactly that long, not a guess.
  const resumeAt = new Date(now + 45 * 60 * 1000);
  assert.equal(sweeper.deferUntil('human_active', { resume_at: resumeAt }, agent).getTime(), resumeAt.getTime());
  // No resume time on the conversation: a short, bounded wait rather than forever.
  const blind = sweeper.deferUntil('human_active', { resume_at: null }, agent).getTime();
  assert.ok(blind > now && blind <= now + 6 * 60 * 1000, 'a blind wait stays short');
  // The cooldown lifts a fixed distance after the LAST reply.
  const lastReply = new Date(now - 30 * 1000);
  const cooled = sweeper.deferUntil('cooldown', { last_ai_reply_at: lastReply }, agent).getTime();
  assert.ok(cooled >= lastReply.getTime() + 90 * 1000 - 5, 'waits out the full cooldown');
});

// ---- money --------------------------------------------------------------------------------------
test('only a genuinely local model is free; anything unpriced is estimated, never zero', () => {
  const local = pricing.estimateCost({ provider: 'ollama', model: 'llama3', tokensIn: 5000, tokensOut: 2000 });
  assert.equal(local.inr, 0);
  assert.equal(local.source, 'local');

  // A paid gateway behind an OpenAI-shaped URL used to be priced as if it were local.
  const gateway = pricing.estimateCost({ provider: 'openai_compatible', model: 'gpt-4o', tokensIn: 5000, tokensOut: 2000 });
  assert.ok(gateway.inr > 0, 'a LiteLLM / Azure gateway costs real money');
  assert.equal(gateway.source, 'estimated');

  // A model the table has never heard of must still bound the monthly cap.
  const unknown = pricing.estimateCost({ provider: 'openai', model: 'some-model-shipped-tomorrow', tokensIn: 5000, tokensOut: 2000 });
  assert.ok(unknown.inr > 0);
  assert.equal(unknown.source, 'estimated');

  // A known model still prices from the table, and a provider-reported cost still wins.
  assert.equal(pricing.estimateCost({ provider: 'openai', model: 'gpt-4o-mini', tokensIn: 1000, tokensOut: 500 }).source, 'table');
  assert.equal(pricing.estimateCost({ provider: 'openrouter', model: 'x', costUsd: 0.02 }).source, 'provider');
});

// ---- a send that never left the process ---------------------------------------------------------
test('a connect-phase failure is provably unsent; anything mid-flight is not', () => {
  const dns = Object.assign(new TypeError('fetch failed'), { cause: { code: 'ENOTFOUND' } });
  const refused = Object.assign(new TypeError('fetch failed'), { cause: { code: 'ECONNREFUSED' } });
  const reset = Object.assign(new TypeError('fetch failed'), { cause: { code: 'ECONNRESET' } });
  assert.equal(neverSent(dns), true);
  assert.equal(neverSent(refused), true);
  assert.equal(neverSent(reset), false, 'a reset mid-flight may already have been delivered');
  assert.equal(neverSent(new Error('something')), false, 'an unreadable cause proves nothing');
  // undici reports every happy-eyeballs attempt together.
  const all = Object.assign(new TypeError('fetch failed'), {
    cause: new AggregateError([{ code: 'ECONNREFUSED' }, { code: 'EHOSTUNREACH' }]),
  });
  assert.equal(neverSent(all), true);
});
