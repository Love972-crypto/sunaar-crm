'use strict';
// ============================================================================
// Anti-spam guards for the AI agent (26-Sep-2026). Meta restricted a tenant's WhatsApp number for
// "sending spam": the bot answered every message fragment separately (up to 24 messages a day to one
// person), asked for the same details again and again, and kept typing when customers asked for a
// call. Most strings below are taken from that tenant's real conversations.
// Pure functions only: no database, no network.
// ============================================================================
const { test } = require('node:test');
const assert = require('node:assert/strict');

const g = require('../src/services/aiReplyGuards');
const aiAgents = require('../src/services/aiAgents');
const { config } = require('../src/config');

// ---- acknowledgements --------------------------------------------------------------------------
test('ok / thanks / emoji / sticker need no answer; a real reply always does', () => {
  for (const t of ['ok', 'Ok 👍', 'okkk', 'thanks', 'Thank you so much', 'thanku ji', '👍', '🙏🙏', 'hmm', 'theek hai', 'ok thanks',
    'Thanks for the info', 'Thank you for your help']) {
    assert.equal(g.isAckOnly('text', t), true, t);
  }
  // Answers to something the bot asked, or a new question, are never swallowed.
  for (const t of ['ji', 'ji sir', 'yes', 'haan', 'no', 'ok send designs', 'ok?', 'Gold jewellery', 'hi', 'Call me', 'ok details bhejo', 'good morning']) {
    assert.equal(g.isAckOnly('text', t), false, t);
  }
  assert.equal(g.isAckOnly('sticker', null), true);
  assert.equal(g.isAckOnly('request_welcome', null), false, 'a customer opening the chat is still greeted');
  assert.equal(g.isAckOnly('image', null), false, 'a photo may be the question itself');
  assert.equal(g.isAckOnly('audio', null), false, 'so may a voice note');
});

test('Devanagari ok / thanks are acknowledgements too', () => {
  for (const t of ['ठीक है', 'धन्यवाद', 'शुक्रिया', 'ओके', 'अच्छा', 'थैंक यू', 'जी धन्यवाद 🙏']) {
    assert.equal(g.isAckOnly('text', t), true, t);
  }
});

test('only typed text can be a plain "ok": a captioned photo or a tapped button is the customer saying something', () => {
  for (const [type, text] of [['image', '👆'], ['image', 'ok'], ['video', '👍'], ['document', 'Thanks'], ['button', 'OK'], ['interactive', 'Thanks']]) {
    assert.equal(g.isAckOnly(type, text), false, `${type} ${text}`);
  }
});

// ---- one answer per burst ----------------------------------------------------------------------
const turn = (role, text, extra = {}) => ({ role, text, type: 'text', content: text || `[customer sent a ${extra.type || 'text'}]`, ...extra });
const at = (s) => new Date(Date.UTC(2026, 8, 26, 10, 0, 0) + s * 1000);

test('a burst is answered once, covering every message since the last reply', () => {
  const b = g.analyzeBurst([
    turn('user', 'Hello! Can I get more info on this?'),
    turn('assistant', 'Sure! What would you like to know?'),
    turn('user', 'Gold jewellery'),
    turn('user', 'price?'),
    turn('user', 'ok'),
  ]);
  assert.equal(b.pending, 3);
  assert.equal(b.alreadyAnswered, false);
  assert.equal(b.ackOnly, false, 'a question hides behind the trailing "ok"');
  assert.equal(b.latestQuestion, 'price?', 'the FAQ looks up the question, not the "ok"');
  assert.equal(b.queryText, 'Gold jewellery\nprice?');
  assert.equal(b.questionCount, 2, 'two questions: the FAQ shortcut steps aside for the model');
});

test('"hello?" or "still there?" is a nudge, not a second question', () => {
  const b = g.analyzeBurst([turn('assistant', 'Hi!'), turn('user', 'Still there?'), turn('user', 'What are your store timings?')]);
  assert.equal(b.questionCount, 1, 'the FAQ may still answer the one real question');
  assert.equal(b.latestQuestion, 'What are your store timings?');
  const c = g.analyzeBurst([turn('assistant', 'Hi!'), turn('user', 'price of 2BHK?'), turn('user', 'hello??')]);
  assert.equal(c.latestQuestion, 'price of 2BHK?', 'the lookup searches the question, not the nudge after it');
  const d = g.analyzeBurst([turn('assistant', 'Hi!'), turn('user', 'Do you have 3BHK ready to move in Sector 50?'), turn('user', 'What are your office timings?')]);
  assert.equal(d.questionCount, 2, 'two real questions go to the model, which reads both');
});

test('an old unanswered message no longer drives the burst', () => {
  const ago = (min) => new Date(Date.now() - min * 60 * 1000);
  const b = g.analyzeBurst([
    { ...turn('assistant', 'Hi!'), at: ago(3 * 24 * 60) },
    { ...turn('user', 'Call me'), at: ago(3 * 24 * 60) }, // three days ago, while the model was down
    { ...turn('user', 'ok'), at: ago(0) },
  ]);
  assert.equal(b.contact, null, 'a three-day-old "call me" does not hand over again');
  assert.equal(b.ackOnly, true);
  assert.equal(b.alreadyAnswered, false);
});

test('a question that waited is never dropped because an "ok" came in later', () => {
  const b = g.analyzeBurst([
    turn('assistant', 'hi', { at: at(-300), sentBy: 'ai_agent' }),
    turn('user', 'do you have 3BHK in Noida?', { at: at(0) }),
    turn('user', 'ok', { at: at(1200) }),
  ], { ownAt: at(0) });
  assert.equal(b.ackOnly, false, "the job's own question is always part of its burst");
  assert.equal(b.latestQuestion, 'do you have 3BHK in Noida?');
});

test('nothing new since the last reply means the message was already answered', () => {
  const b = g.analyzeBurst([turn('user', 'timings?'), turn('assistant', 'We are open 10 to 8.')]);
  assert.equal(b.alreadyAnswered, true);
});

test('a message typed while the model was writing is still unanswered, and is read last', () => {
  const turns = [
    turn('user', 'Gold chain price?', { at: at(0) }),
    turn('user', 'Aur 18k me kitna?', { at: at(75) }), // logged before the reply, which went out at 90s
    turn('assistant', '22K gold chains start at Rs. 45,000.', { at: at(90), sentBy: 'ai_agent', readUpto: at(0).toISOString() }),
  ];
  assert.deepEqual(g.inReadingOrder(turns).map((t) => t.text), ['Gold chain price?', '22K gold chains start at Rs. 45,000.', 'Aur 18k me kitna?']);
  const b = g.analyzeBurst(turns);
  assert.equal(b.alreadyAnswered, false);
  assert.equal(b.latestQuestion, 'Aur 18k me kitna?');
  // A reply that had read everything still closes the burst.
  assert.equal(g.analyzeBurst([turns[0], turns[1], { ...turns[2], readUpto: at(75).toISOString() }]).alreadyAnswered, true);
});

test('a broadcast, an automation or a system message is not an answer', () => {
  assert.equal(g.analyzeBurst([turn('user', 'price of 2BHK?'), turn('assistant', 'Welcome to ABC!', { sentBy: 'automation' })]).alreadyAnswered, false);
  assert.equal(g.analyzeBurst([turn('user', 'price?'), turn('assistant', 'Big Diwali sale!', { isBroadcast: true })]).alreadyAnswered, false);
  assert.equal(g.analyzeBurst([turn('user', 'price?'), turn('assistant', 'It is 45,000.', { sentBy: 'ai_agent' })]).alreadyAnswered, true);
  assert.equal(g.analyzeBurst([turn('user', 'price?'), turn('assistant', 'It is 45,000.', { sentBy: null })]).alreadyAnswered, true, 'a colleague typed it');
});

test('a lone "ok" is silence, unless the bot had just asked a question', () => {
  assert.equal(g.analyzeBurst([turn('assistant', 'We are open 10 to 8.'), turn('user', 'ok')]).ackOnly, true);
  for (const asked of ['Shall I share some designs?', 'Shall I share the brochure? 😊', 'Would you like the price list? Let me know!',
    'Would you like the price list?\n\nSomeone from ABC will call you.']) {
    assert.equal(g.analyzeBurst([turn('assistant', asked), turn('user', 'ok')]).ackOnly, false, asked);
  }
  assert.equal(g.analyzeBurst([turn('assistant', 'Shall I share some designs?'), turn('user', null, { type: 'sticker' })]).ackOnly, true,
    'a sticker never answers anything');
});

test('"msg mat karo" typed after the question is honoured; a question after it re-opens the chat', () => {
  const isStop = aiAgents.detectStopInbound;
  const b = g.analyzeBurst([turn('assistant', 'Hi!'), turn('user', 'price of 2BHK?'), turn('user', 'msg mat karo')], { isStop });
  assert.equal(b.stopped && b.stopped.text, 'msg mat karo');
  assert.equal(g.analyzeBurst([turn('assistant', 'Hi!'), turn('user', 'msg mat karo'), turn('user', 'sorry, price batao')], { isStop }).stopped, null);
});

// ---- asking for details ------------------------------------------------------------------------
test('requests for name / city / budget are recognised; statements are not', () => {
  const asks = [
    'Hello Biswajit! I\'m here to help you with your jewellery needs. Could you please share your name, phone number, city, and budget so I can assist you better?',
    'Yes, all our showrooms are open daily. Let me know your city, and I\'ll help you find the nearest one.',
    'Aap kis city se ho?',
    'Apna budget bataiye, main designs bhejta hoon.',
  ];
  for (const t of asks) assert.equal(g.asksForDetails(t), true, t);
  const statements = [
    'We offer a beautiful range of gold, diamond, bridal, kundan, men’s, and daily-wear jewellery. Would you like help picking something special?',
    'Our showroom number is 98765 43210. We are open 10 to 8.',
    'The current gold rate changes live. You can check it on our website.',
  ];
  for (const t of statements) assert.equal(g.asksForDetails(t), false, t);
  assert.equal(g.countDetailAsks([...asks, ...statements]), asks.length);
});

test('the usual ways a model asks again are all counted', () => {
  for (const t of ['Could you please share your details?', 'Could you please share the following details:\n\n1. Name\n2. City\n3. Budget',
    'To help you better, please share:\n\n• Your name\n• City\n• Budget\n\nThanks!', 'Please share:\n1. Name\n2. City',
    'Where are you located?', 'Where are you from?', 'Aap kahan se ho?', 'What is your price range?', 'Budget kya hai?', 'aapka budget kitna hai',
    'Naam btaiye', 'Apna naam bta do', 'आपका नाम क्या है?', 'आप किस शहर से हैं?', 'आपका बजट कितना है?',
    'Before I suggest designs, a few quick questions: your name, your city and your budget.', 'May I know your good name?', 'Which city are you from?']) {
    assert.equal(g.asksForDetails(t), true, t);
  }
});

test('product, design and showroom details are not the customer\'s details', () => {
  for (const t of ['Give us a call on our showroom number 98765 43210.', 'Please share the design number or a screenshot and I will check the price.',
    'Kindly share the product code or item number from the catalogue.', 'Which location is convenient for you, C-Scheme or Malviya Nagar?',
    'Which name should we engrave on the ring?', 'Design number bata dijiye, main price check karke batata hoon.',
    'We have noted your city as Jaipur.', "I'll send the designs to your number shortly.",
    g.callbackText('Sunaar'), g.holdingText({}, 'Sunaar')]) {
    assert.equal(g.asksForDetails(t), false, t);
  }
});

test('from the hard limit on, only the asking sentences are removed, and the rest stays as written', () => {
  assert.equal(g.stripDetailAsks('Yes, all our showrooms are open daily. Let me know your city, and I\'ll help you find the nearest one.'),
    'Yes, all our showrooms are open daily.');
  assert.equal(g.stripDetailAsks('Could you share your city and budget?'), '', 'nothing left → the sweeper hands over');
  assert.equal(g.stripDetailAsks('We have lovely bridal sets. Could you share your budget (e.g. 50k, 1 lakh) so I can suggest the right ones?'),
    'We have lovely bridal sets.', '"e.g." does not end a sentence');
  assert.equal(g.stripDetailAsks('Please share your budget in Rs. so that I can shortlist designs for you.'), '');
  assert.equal(g.stripDetailAsks('Here are some options: 1. Gold chain - Rs. 45,000\n2. Diamond ring - Rs. 80,000\n\nCould you share your budget? I can check stock.'),
    'Here are some options: 1. Gold chain - Rs. 45,000\n2. Diamond ring - Rs. 80,000\n\nI can check stock.', 'line breaks survive');
  assert.ok(config.ai.detailsAskSoft === 2 && config.ai.detailsAskHard === 3, 'owner decision: 2 asks, 3 at most');
});

test('a greeting or an emoji left on its own is not worth sending', () => {
  for (const t of ['Hello Biswajit!', 'Sure!', '😊', '']) assert.equal(g.hasSubstance(t), false, t);
  for (const t of ['We have lovely bridal sets.', 'Sure, we make custom name pendants!', 'Namaste! 🙏\n\nHumare paas bridal sets hain.']) {
    assert.equal(g.hasSubstance(t), true, t);
  }
});

test('the prompt says how often the bot already asked, and never to ask for the phone on WhatsApp', () => {
  const agent = { business_name: 'Sunaar', tone: 'friendly', language: 'auto', handoff_enabled: true };
  const wa = aiAgents.buildSystemParts(agent, { channel: 'whatsapp' });
  assert.match(wa.stable, /already have the customer's phone number/);
  assert.doesNotMatch(aiAgents.buildSystemParts(agent, { channel: 'instagram' }).stable, /already have the customer's phone number/);
  const twice = aiAgents.buildSystemParts(agent, { channel: 'whatsapp', detailAsks: 2, detailAsksSoft: 2, captured: { city: 'Jaipur', budget: '50k', _saved: ['city'] } });
  assert.match(twice.volatile, /asked this customer for their details 2 times\. Do NOT ask/);
  assert.match(twice.volatile, /city: Jaipur, budget: 50k/);
  assert.doesNotMatch(twice.volatile, /_saved/);
  assert.equal(twice.stable, wa.stable, 'the counts live in the volatile part, so the cached prefix is unchanged');
  assert.match(aiAgents.buildSystemParts(agent, { channel: 'whatsapp', detailAsks: 1, detailAsksSoft: 2 }).volatile, /details 1 time\. Do not ask again unless/);
  assert.match(aiAgents.buildSystemParts(agent, { channel: 'whatsapp', detailAsks: 2, detailAsksSoft: 3 }).volatile, /details 2 times\. Do not ask again unless/,
    'the real count, not "once"');
});

// ---- call / person requests ----------------------------------------------------------------------
test('"call me" reaches a person; "no call, only msg" does not', () => {
  for (const t of ['U call me', 'Please call me', 'Call me after 11.30 am', 'call karo', 'मुझे कॉल करो',
    'Es number pr to koi call message nhi lag raha hai']) {
    assert.equal(g.detectContactRequest(t), 'call', t);
  }
  for (const t of ['I want to talk to a human please', 'HUMAN', 'baat karni hai manager se']) {
    assert.equal(g.detectContactRequest(t), 'human', t);
  }
  for (const t of ['No call me .. only msg', 'Call or message mat kar or galti se hoga msg  aa gese no call no message',
    'what is the price', 'Sorry I am not interested,your prompt response is too delayed']) {
    assert.equal(g.detectContactRequest(t), null, t);
  }
  const b = g.analyzeBurst([turn('assistant', 'Hi!'), turn('user', 'Call me'), turn('user', 'ok')]);
  assert.equal(b.contact, 'call', 'a call request earlier in the burst still counts');
  assert.match(g.callbackText('Sunaar'), /will call you shortly/);
});

test('a customer who refuses calls is never promised one', () => {
  for (const t of ["Don't contact me", 'Please do not contact me again', "I don't want anyone to call me", 'Mujhe call nahi chahiye, sirf price bhejo',
    'Mujhe call nahi karna', 'I told you not to call me', 'Abhi call nahi utha sakta, msg karo', 'कॉल करना मत', 'Why did you call me?']) {
    assert.equal(g.detectContactRequest(t), null, t);
  }
  assert.equal(g.analyzeBurst([turn('assistant', 'Hi!'), turn('user', 'Call me'), turn('user', 'Sorry, no call. Only msg please')]).contact, null,
    'the newest word on calls wins');
});

test('the other ways customers ask for a call or a person are recognised', () => {
  for (const t of ['No, call me', 'Nahi, mujhe call karo', 'Call karo, message mat karo', 'call kar lo', 'Call karein', 'Aap call kar sakte ho?',
    'phone karna', "Why didn't you call me?", 'abhi tak call nahi aaya', 'Please call me on this no. 9876543210', 'koi phone nahi utha raha']) {
    assert.equal(g.detectContactRequest(t), 'call', t);
  }
  for (const t of ['Human please', 'HUMAN 🙏', 'human?', 'Human ji', 'Kisi se baat karwa do', 'Owner se baat kara dijiye', 'Can I talk to the owner?',
    'किसी से बात करवा दो', 'मुझे किसी इंसान से बात करनी है']) {
    assert.equal(g.detectContactRequest(t), 'human', t);
  }
});

test('talking to family, or about a topic, is not a request for staff', () => {
  for (const t of ['Let me talk to someone at home and get back to you', 'I will speak to someone in my family and confirm',
    'Mujhe ring ke design ke baare me baat karni hai', 'I want a gold ring', "I don't want to talk to a human"]) {
    assert.equal(g.detectContactRequest(t), null, t);
  }
});

// ---- volume ceiling ------------------------------------------------------------------------------
test('the daily cap is a safety net: the agent\'s own value, never above the platform ceiling', () => {
  assert.equal(config.ai.maxRepliesPerDayCeiling, 25);
  assert.equal(g.effectiveDailyCap({ max_replies_per_day: 40 }), 25);
  assert.equal(g.effectiveDailyCap({ max_replies_per_day: 1000 }), 25);
  assert.equal(g.effectiveDailyCap({ max_replies_per_day: 10 }), 10);
  assert.equal(g.effectiveDailyCap({}), 25);
});

test('a WhatsApp reply waits out a 60-second burst window by default', () => {
  // Tests park jobs with AI_ENQUEUE_DELAY_MS; the default window comes from config.
  assert.equal(require('../src/config').config.ai.burstWindowMs, Number(process.env.AI_BURST_WINDOW_MS || 60000));
});

// ---- Meta account signals -----------------------------------------------------------------------
const wrap = (field, value, id = 'WABA') => ({ object: 'whatsapp_business_account', entry: [{ id, changes: [{ field, value }] }] });

test('a flag, restriction or ban from Meta pauses the bot; a reinstatement or upgrade does not', () => {
  const pause = (p) => g.metaAccountSignals(p).some((s) => s.pause);
  assert.equal(pause(wrap('account_update', { event: 'ACCOUNT_VIOLATION', violation_info: { violation_type: 'SPAM' } })), true);
  assert.equal(pause(wrap('account_update', { event: 'ACCOUNT_RESTRICTION', restriction_info: [{ restriction_type: 'RESTRICTED_BIZ_INITIATED_MESSAGING' }] })), true);
  assert.equal(pause(wrap('account_update', { event: 'DISABLED_UPDATE', ban_info: { waba_ban_state: ['DISABLE'] } })), true);
  // Meta's documented shape sends the ban state as a string.
  assert.equal(pause(wrap('account_update', { event: 'DISABLED_UPDATE', ban_info: { waba_ban_state: 'SCHEDULE_FOR_DISABLE' } })), true);
  assert.equal(pause(wrap('account_update', { event: 'DISABLED_UPDATE', ban_info: { waba_ban_state: 'REINSTATE' } })), false);
  assert.equal(pause(wrap('account_update', { event: 'DISABLED_UPDATE', ban_info: { waba_ban_state: ['REINSTATE'] } })), false);
  // phone_number_quality_update now only carries onboarding and throughput upgrades.
  assert.equal(pause(wrap('phone_number_quality_update', { event: 'THROUGHPUT_UPGRADE', current_limit: 'TIER_UNLIMITED' })), false);
  assert.equal(pause(wrap('phone_number_quality_update', { event: 'ONBOARDING', current_limit: 'TIER_250' })), false);
  assert.equal(pause(wrap('account_update', { event: 'VERIFIED_ACCOUNT' })), false);
  assert.deepEqual(g.metaAccountSignals(wrap('messages', { messages: [] })), [], 'ordinary payloads carry no signal');
  assert.deepEqual(g.metaAccountSignals(null), []);
  const s = g.metaAccountSignals(wrap('account_update', { event: 'ACCOUNT_VIOLATION', violation_info: { violation_type: 'SPAM' } }, '102290129340398'))[0];
  assert.match(s.detail, /violation: SPAM/);
  assert.equal(s.wabaId, '102290129340398', 'the entry id names the WhatsApp account, so another tenant is never paused');
});

test('only account-level send errors stop the bot', () => {
  for (const code of [368, '131031', 131048, 131064]) assert.equal(g.isAccountBlockCode(code), true, String(code));
  for (const code of [131026, 131047, 131049, 131056, 190, null, undefined, 'timeout']) assert.equal(g.isAccountBlockCode(code), false, String(code));
});

test('the holding line uses the owner\'s handover text when there is one', () => {
  assert.equal(g.holdingText({ handoff_message: '  Hamari team aapko jaldi call karegi.  ' }, 'Sunaar'), 'Hamari team aapko jaldi call karegi.');
  assert.match(g.holdingText({}, 'Sunaar'), /Someone from Sunaar will get back to you shortly/);
});
