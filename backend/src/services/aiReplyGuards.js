'use strict';
// ============================================================================
// Anti-spam guards for the AI agent (26-Sep-2026). Meta restricted a tenant's WhatsApp number for
// "sending spam" although every message was an AI reply to a customer who wrote first. The bot had
// answered each message fragment separately (up to 24 messages a day to one person), asked for the
// same details again and again, and kept typing when customers asked for a call.
//
// Pure functions only (no database, no network), so the rules are unit-tested in
// test/aiSpamGuards.test.js. The sweeper (jobs/aiReplySweeper.js) and the webhook
// (routes/webhooks.js) apply them.
// ============================================================================
const { config } = require('../config');

// ---- acknowledgements ------------------------------------------------------------------------
// Words that close a turn rather than open one. yes / no / haan / ji are deliberately NOT here: they
// answer something, and dropping them would leave a customer who said "yes, send designs" unanswered.
const THANKS = ['thanks', 'thank you', 'thanku', 'thank u', 'thx'];
const THANKS_FOR = ['for the info', 'for info', 'for the information', 'for the details', 'for your help', 'for the help',
  'for the reply', 'for your reply', 'for reply', 'for your response', 'for the response', 'for your time', 'for the update'];
const ACK_PHRASES = [
  'thank you so much', 'thank you very much', 'thanks a lot', 'thank you', 'thank u', 'thankyou', 'thanku',
  'thanks', 'thank', 'thanx', 'thnx', 'thnks', 'thx', 'tysm', 'ty',
  ...THANKS.flatMap((t) => THANKS_FOR.map((f) => `${t} ${f}`)),
  'okay', 'okey', 'ok', 'k', 'hmm', 'hm', 'nice', 'good', 'great', 'cool', 'done', 'noted',
  'theek hai', 'thik hai', 'theek h', 'thik h', 'theek he', 'thik he', 'acha', 'achha', 'accha', 'achcha',
  'shukriya', 'dhanyavad', 'dhanyawad', 'dhanyavaad',
  'ठीक है', 'ठीक हैं', 'ठीक', 'ओके', 'ओक', 'धन्यवाद', 'शुक्रिया', 'थैंक यू', 'थैंक्यू', 'थैंक्स', 'अच्छा', 'अच्छी बात', 'बढ़िया', 'हम्म',
];
const ACK_FILLERS = ['ji', 'sir', 'mam', 'maam', 'madam', 'bhai', 'bro', 'dear', 'so', 'much', 'very', 'जी', 'सर', 'भाई', 'है', 'हैं'];
// Longest first, so "thank you" is removed before "thank" and "ok" before "k".
const ACK_TOKENS_RE = new RegExp(
  `(?:^|\\s)(?:${[...ACK_PHRASES].sort((a, b) => b.length - a.length).map((p) => p.replace(/\s+/g, '\\s+')).join('|')})(?=\\s|$)`,
  'gu',
);
const ACK_FILLERS_RE = new RegExp(`(?:^|\\s)(?:${ACK_FILLERS.join('|')})(?=\\s|$)`, 'gu');
// Stretched spellings: "okkk", "okayyy", "thanksss", "hmmmm" (only a repeated LAST letter, so
// "good" and "achha" are left alone).
function squeeze(word) { return word.replace(/([a-z])\1+$/, '$1'); }

// Types that never need an answer: a sticker or a reaction. (request_welcome, the customer opening
// the chat, is still greeted as before.)
const SILENT_TYPES = new Set(['sticker', 'reaction']);

function isAckOnly(type, text) {
  const kind = String(type || '');
  if (SILENT_TYPES.has(kind)) return true;
  // Only typed text can be a plain "ok". A photo captioned 👆, a voice note, a tapped button or a
  // shared location is the customer saying something.
  if (kind && kind !== 'text') return false;
  const raw = String(text || '').trim();
  if (!raw) return false;
  if (raw.length > 40 || raw.includes('?')) return false;
  // Emoji or punctuation only (👍, 🙏, "!!").
  if (!/[\p{L}\p{N}]/u.test(raw)) return true;
  // \p{M} is kept: Devanagari vowel signs are marks, and "ठीक है" must stay "ठीक है".
  const norm = raw.toLowerCase()
    .replace(/[^\p{L}\p{M}\p{N}\s]/gu, ' ')
    .split(/\s+/).filter(Boolean).map(squeeze).join(' ');
  const withoutAck = ` ${norm} `.replace(ACK_TOKENS_RE, ' ').replace(/\s+/g, ' ').trim();
  if (withoutAck === norm) return false; // no acknowledgement word at all ("ji", "ji sir" are answers)
  return ` ${withoutAck} `.replace(ACK_FILLERS_RE, ' ').trim() === '';
}

// ---- the message, unit by unit ---------------------------------------------------------------------
// Sentences, except that a line ending in ":" keeps the list under it ("please share:\n1. Name\n2. City")
// and "Rs.", "e.g." or "1." never end one. Each unit carries the whitespace that followed it, so
// dropping units leaves the rest of the message exactly as it was written.
const ABBREV_END_RE = /(?:^|[\s(])(?:rs|no|nos|e\.g|i\.e|approx|mr|mrs|ms|dr|sr|st|vs|ft|kg|gm|gms|ct|inr|ref|min|max)\.$/i;
const LIST_NUMBER_END_RE = /(?:^|\s)(?:\d{1,2}|[a-z])[.)]$/i;
const LIST_ITEM_RE = /^\s*(?:[-•*▪●◦–]|\d{1,2}[.)])\s+\S/;

function units(text) {
  const lines = String(text || '').split('\n');
  const out = [];
  let i = 0;
  while (i < lines.length) {
    if (/:\s*$/.test(lines[i])) {
      let end = i;
      for (let j = i + 1; j < lines.length && (LIST_ITEM_RE.test(lines[j]) || !lines[j].trim()); j += 1) {
        if (LIST_ITEM_RE.test(lines[j])) end = j;
      }
      if (end > i) {
        out.push({ text: lines.slice(i, end + 1).join('\n'), sep: end === lines.length - 1 ? '' : '\n' });
        i = end + 1;
        continue;
      }
    }
    const parts = lines[i].split(/(?<=[.!?।])(\s+)/);
    const pieces = [];
    let cur = '';
    for (let k = 0; k < parts.length; k += 2) {
      cur += parts[k];
      const ws = parts[k + 1] || '';
      if (ws && (ABBREV_END_RE.test(cur) || LIST_NUMBER_END_RE.test(cur))) { cur += ws; continue; }
      pieces.push({ text: cur, sep: ws });
      cur = '';
    }
    if (cur) pieces.push({ text: cur, sep: '' });
    if (!pieces.length) pieces.push({ text: '', sep: '' });
    if (i < lines.length - 1) pieces[pieces.length - 1].sep += '\n';
    out.push(...pieces);
    i += 1;
  }
  return out;
}

// ---- asking for the customer's details ---------------------------------------------------------
// A unit asks for details when it asks for THE CUSTOMER'S name / city / budget / number: "your city",
// "aapka budget", "where are you located", "naam bataiye". The business's own details ("our showroom
// number") and product details ("the design number", "which name to engrave") are not asks.
const DETAIL = '(?:good\\s+name|full\\s+name|name|naam|city|shahar|shehar|sheher|location|area|address|pin\\s?code|pincode|budget|price\\s+range|range|phone|mobile|number|contact|details?)';
const POSSESSIVE = '(?:your|ur|yr|aapka|aapki|aapke|apka|apki|apke|apna|apni|apne|tumhara|tumhari|tumhare|aap\\s+ka|aap\\s+ki|aap\\s+ke)';
const POSSESSED_RE = new RegExp(`\\b${POSSESSIVE}\\s+(?:[a-z]+\\s+){0,2}?${DETAIL}\\b`, 'i');
const POSSESSED_DEV_RE = /(आपका|आपकी|आपके|अपना|अपनी|अपने|तुम्हारा|तुम्हारी)\s*(?:\S+\s+)?(नाम|शहर|सिटी|बजट|पता|लोकेशन|नंबर|नम्बर|मोबाइल|डिटेल|एरिया)/u;
// Wording that is an ask by itself.
const ASK_PHRASE_RE = new RegExp([
  '\\bwhere\\s+(?:are|r)\\s+(?:you|u)\\s+(?:located|based|from|staying|living)',
  '\\bwhich\\s+(?:city|area|location|place|state)\\s+(?:are|r|do)\\s+(?:you|u)',
  '\\b(?:are|r)\\s+(?:you|u)\\s+from\\s+which',
  '\\bwhat\\s+should\\s+i\\s+call\\s+you',
  '\\b(?:aap|ap)\\s+(?:kaha|kahan|kahaan|kidhar)\\s+se',
  '\\b(?:aap|ap)\\s+(?:kis|kaunse|konse|kon\\s+se|kaun\\s+se)\\s+(?:city|shahar|shehar|sheher|area|jagah|state)',
  '\\bkis\\s+(?:city|shahar|shehar|sheher|area|jagah)\\s+se',
  '\\b(?:budget|price\\s+range)\\s+(?:kya|kitna|kitni|kitne|ba?ta?(?:iye|ye|yein|yen|en|o)|ba?ta?\\s+(?:do|dijiye))',
  '\\b(?:naam|name)\\s+(?:kya|ba?ta?(?:iye|ye|yein|yen|en|o)|ba?ta?\\s+(?:do|dijiye|dena))',
  "\\bwhat(?:'s|\\s+is)\\s+(?:the\\s+)?(?:budget|price\\s+range)",
  '\\b(?:share|send|provide|tell)\\s+(?:me\\s+|us\\s+)?(?:a\\s+few|some|the\\s+following|following|these|basic|below|few|quick)\\s+details',
  '\\bdetails?\\s+(?:share|bhej|ba?ta?|de\\s+do|dijiye|send)',
].join('|'), 'i');
const ASK_PHRASE_DEV_RE = /(किस|कौन\s*से|कौनसे)\s+(शहर|सिटी|एरिया|जगह)|(कहाँ|कहां)\s+से|(नाम|बजट|शहर)\s*(क्या|कितना|बताइए|बताइये|बताएं|बताओ|बता\s*दीजिए)/u;
// A request or a question around a possessed detail ("Let me know your city", "your name?").
const REQUEST_RE = /\?|\b(share|send|provide|tell|mention|give|let\s+me\s+know|let\s+us\s+know|may\s+i|can\s+i|could\s+you|can\s+you|would\s+you|what|which|where|kindly|please|pls|plz|questions?|ba?ta?(?:iye|ye|yein|yen|en|o)|ba?ta?\s+(?:do|dijiye)|bhej|likh|dijiye|kya|kitna|kitni|kaun|kon|kis|kaha|kahan)\b|क्या|कितना|कितनी|बताइए|बताइये|बताएं|बताओ|भेज|किस|कहाँ|कहां|दीजिए/iu;
// Details that are not the customer's own, or that the bot is sending TO them.
const NOT_THEIRS_RE = /\b(?:design|product|item|order|tracking|invoice|bill|model|article|catalogue|catalog|style|size|booking|reference|ref|receipt|transaction|payment|upi|account|showroom|store|shop|our|hamara|humara|hamari|humari)\s+(?:number|no|name|code|location|address|details?)\b|\b(?:to|on|at)\s+(?:your|ur|aapke|aapka)\s+(?:whatsapp\s+)?(?:number|phone|mobile|address|location)\b/gi;
// "Please share:\n1. Name\n2. City": a request above a list of bare details.
const LIST_DETAIL_RE = /^\s*(?:[-•*▪●◦–]|\d{1,2}[.)])\s*(?:your\s+)?(?:full\s+|good\s+)?(?:name|naam|city|budget|location|area|address|phone|mobile|number|contact|pin\s?code|pincode)\b/i;

function isAskUnit(raw) {
  const block = String(raw || '');
  const s = block.replace(/\s+/g, ' ').trim();
  if (!s) return false;
  const t = s.replace(NOT_THEIRS_RE, ' ');
  if (ASK_PHRASE_RE.test(t) || ASK_PHRASE_DEV_RE.test(t)) return true;
  if ((POSSESSED_RE.test(t) || POSSESSED_DEV_RE.test(t)) && REQUEST_RE.test(t)) return true;
  const lines = block.split('\n');
  return lines.length > 2 && REQUEST_RE.test(lines[0]) && lines.slice(1).filter((l) => LIST_DETAIL_RE.test(l)).length >= 2;
}

function asksForDetails(text) {
  return units(text).some((u) => isAskUnit(u.text));
}

// How many of these earlier bot messages asked for details.
function countDetailAsks(texts) {
  return (texts || []).filter((t) => asksForDetails(t)).length;
}

// Remove every unit that asks for details, keeping the rest as written. What remains may be empty.
function stripDetailAsks(text) {
  return units(text).filter((u) => !isAskUnit(u.text)).map((u) => u.text + u.sep).join('')
    .replace(/[ \t]+\n/g, '\n').replace(/\n{3,}/g, '\n\n').trim();
}

// Is there anything worth sending? "Hello Biswajit!", "Sure!" or an emoji on its own is not.
const PLEASANTRY_RE = /^(hi+|hello|hey|namaste|namaskar|dear|sure|great|thanks?|thank\s+you|welcome|ok|okay|of\s+course|absolutely|certainly|glad|happy|ji)\b/i;
function hasSubstance(text) {
  const kept = units(text).filter((u) => {
    const s = u.text.trim();
    return s && !(s.split(/\s+/).length <= 4 && PLEASANTRY_RE.test(s));
  });
  return (kept.map((u) => u.text).join(' ').match(/[\p{L}\p{M}]/gu) || []).length >= 15;
}

// The bot's message invites an answer: a question in its last two sentences, even with an emoji or a
// sign-off after it ("Shall I share designs? 😊", "Would you like the price list? Let me know!").
const TRAILING_DECOR_RE = /[\s\p{Extended_Pictographic}\u{FE0F}\u{200D}.!)\]]+$/u;
function invitesAnswer(text) {
  return units(text).filter((u) => u.text.trim()).slice(-2).some((u) => /\?$/.test(u.text.replace(TRAILING_DECOR_RE, '')));
}

// ---- the customer wants a call or a person -----------------------------------------------------
// Read clause by clause ("No, call me" is a request; "call nahi chahiye, sirf price bhejo" is not),
// and the LAST clause that says something decides.
const CALL_WORD_RE = /\b(call|calls|calling|called|phone|contact)\b|\bring\s+me\b|कॉल|काल|फोन|फ़ोन/i;
const NEGATION_RE = /\b(no|not|dont|don'?t|do\s+not|never|didn'?t|won'?t|nahi|nhi|nai|mat|mt|band)\b|मत|नहीं|नही/i;
// "this no." / "mobile no" is a number, not a "no".
const NUMBER_ABBR_RE = /\b(this|my|mobile|phone|contact|whatsapp|same|above|given|ur|your|on|is|ka|pe|par)\s+no\b\.?/gi;
// Our line does not connect / nobody picks up → they want to be called.
const NOT_CONNECTING_RE = /\b(call|calls|phone|number)\b[^,.;!?\n]{0,30}\b(nahi|nhi|nai|not|na)\b[^,.;!?\n]{0,12}\b(lag|lg|lagta|lagti|lagg|connect|connecting|connected|ja\s+rah|ja\s+rh|mil\s+rah|mil\s+rh)/i;
const PICKUP_RE = /\b(aap|aapka|aapki|koi|you|nobody|no\s*one|your\s+(?:team|staff|number|phone))\b[^,.;!?\n]{0,30}\b(nahi|nhi|nai|not|didn'?t|don'?t|never)\b[^,.;!?\n]{0,15}\b(utha|uthat|uthay|uthaa|pick|picked|picking|receiv|answer|lift)|\b(nobody|no\s*one)\b[^,.;!?\n]{0,20}\b(pick|answer|receiv|lift)/i;
// A call they expected and never got.
const CALL_EXPECTED_RE = /\b(call|phone)\s+(nahi|nhi|nai|not)\s+(aaya|aya|aayi|ayi|aai|kiya|kia|kara|aa\s*r[a]?h|received|came)|\b(didn'?t|did\s+not|haven'?t|have\s+not|never|not)\s+(get|got|receive|received|gotten)\s+(a\s+|any\s+|the\s+|your\s+)?call|\b(no\s*one|nobody)\b[^,.;!?\n]{0,20}\b(call|called|calling)\b|\b(why|kyu|kyun|kyon|kiu)\b[^,.;!?\n]{0,25}\b(nahi|nhi|didn'?t|did\s+not|haven'?t|not)\b[^,.;!?\n]{0,15}\b(call|called)\b|\b(call|called)\b[^,.;!?\n]{0,15}\b(kyu|kyun|kyon)\s+(nahi|nhi)/i;
// Annoyed about a call, not asking for one.
const WHY_CALLED_RE = /\bwhy\s+(did|do|are|r)\s+(you|u)\s+(keep\s+)?(call|calling)\b|\bcall\s+(kyu|kyun|kyon)\s+(kiya|kia|kar|kr)/i;
const ONLY_MSG_RE = /\b(only|sirf|just)\s+(msg|message|messages|text|chat|whatsapp)\b/i;
const CALL_RE = /\b(call\s+me|call\s+back|callback|call\s+karo|call\s+kro|call\s+karein|call\s+krein|call\s+kariye|call\s+kijiye|call\s+(kar|kr)\s*(do|dijiye|dena|na|iye|lo|lijiye|lena|ein|en|sakte|skte|sakti|skti)|call\s+(pls|plz|please)|(please|pls|plz)\s+call|give\s+(me\s+)?a\s+call|(can|could|will)\s+(you|someone|anyone|somebody)\s+(please\s+)?call|mujhe\s+call|muje\s+call|mujhko\s+call|phone\s+(karo|kro|karna|karein|kijiye|kar\s*(do|dijiye|lo))|contact\s+me|ring\s+me)\b/i;
const CALL_DEVANAGARI_RE = /(कॉल|काल|फोन|फ़ोन)\s*(करो|करें|करिए|कीजिए|कर\s*दो|कर\s*दीजिए|करना|कर\s*लो)/u;
// The default disclosure says "Reply HUMAN anytime", so the bare word has to work with a filler or an
// emoji, and even with handover switched off.
const HUMAN_BARE_RE = /^\s*(human|person|agent|insaan|insan|staff|representative)\b[\s\p{P}\p{S}\u{FE0F}\u{200D}]*(?:(please|pls|plz|ji|chahiye|sir|bhai)\b[\s\p{P}\p{S}\u{FE0F}\u{200D}]*)?$/iu;
const HUMAN_RE = new RegExp([
  "\\b(talk|speak|chat|connect|baat)\\s+(to|with)\\s+(a\\s+|an\\s+|the\\s+|your\\s+|ur\\s+|any\\s+|some\\s+)?(real\\s+|live\\s+)?(human|person|agent|executive|staff|manager|owner|someone|somebody|representative|insaan|insan|salesperson|sales\\s+person)\\b",
  '\\b(kisi|aapse|aap\\s+se|apse|owner|malik|manager|staff|insaan|insan|aadmi|executive|person|banda|bande|human|agent)\\s+(se|sai)\\s+(baat|bat)\\b',
  '\\b(baat|bat)\\s+(karwa|karva|krwa|krva|kara|kra|karao|karwao|karvao|krwao|krao)\\b',
  '\\b(baat|bat)\\s+(karni|krni|karna|krna)\\s+(hai|h|he|thi)\\s+(kisi|aapse|apse|owner|malik|manager|staff|insaan|insan|aadmi|executive|person)\\s+se\\b',
  '\\b(real\\s+person|human\\s+agent|live\\s+agent|customer\\s+care|human\\s+support)\\b',
].join('|'), 'i');
const HUMAN_DEV_RE = /(किसी|इंसान|मालिक|मैनेजर|स्टाफ|आपसे)\s*(से)?\s*बात|बात\s*(करवा|करवाओ|करवाइए|करा\s*दो|कराओ|कराइए)|इंसान/u;
// "Let me talk to someone at home" is the customer deferring, not asking for us.
const HUMAN_NOT_US_RE = /\b(at|in|from)\s+(home|my|family|ghar)\b|\b(ghar|family)\s+(pe|par|mein|me|walon|wale)\b|\b(let\s+me|i\s*will|i'll|i\s+shall|i\s+would|i'd)\s+(talk|speak|discuss|chat|check|ask|baat)\b/i;

function clauseSignal(c) {
  if (NOT_CONNECTING_RE.test(c) || PICKUP_RE.test(c) || CALL_EXPECTED_RE.test(c)) return 'call';
  if (WHY_CALLED_RE.test(c)) return 'no_call';
  if (CALL_WORD_RE.test(c) && NEGATION_RE.test(c)) return 'no_call';
  if (ONLY_MSG_RE.test(c)) return 'no_call';
  if (CALL_RE.test(c) || CALL_DEVANAGARI_RE.test(c)) return 'call';
  if (HUMAN_BARE_RE.test(c) || HUMAN_DEV_RE.test(c) || (HUMAN_RE.test(c) && !HUMAN_NOT_US_RE.test(c))) {
    return NEGATION_RE.test(c) ? null : 'human';
  }
  return null;
}

// 'call' | 'human' | 'no_call' (the customer refused calls) | null
function contactSignal(text) {
  const raw = String(text || '');
  if (!raw.trim()) return null;
  let signal = null;
  for (const clause of raw.replace(NUMBER_ABBR_RE, '$1 number').split(/[,.;!?\n।|]+/)) {
    const c = clause.trim();
    if (!c) continue;
    const s = clauseSignal(c);
    if (s) signal = s;
  }
  return signal;
}

// 'call' | 'human' | null
function detectContactRequest(text) {
  const s = contactSignal(text);
  return s === 'no_call' ? null : s;
}

// ---- one answer per burst -----------------------------------------------------------------------
// Unanswered messages older than this (say, from a day the model was down) stay in the history the
// model reads, but they no longer decide whether to answer, what to look up, or whether to hand over:
// a three-day-old "call me" must not hand the chat over again on every new message.
const BURST_LOOKBACK_MS = 15 * 60 * 1000;

const ms = (t) => (t && t.at ? new Date(t.at).getTime() : NaN);

// A reply is logged when it is SENT, so a message the customer typed while the model was writing
// sorts before it. An AI reply records what it read (readUpto); anything newer moves after it, where
// it belongs: still unanswered, and last in the history the model reads next.
function inReadingOrder(turns) {
  const out = [];
  for (const t of Array.isArray(turns) ? turns : []) {
    const cut = t && t.role === 'assistant' && t.readUpto ? new Date(t.readUpto).getTime() : NaN;
    if (!Number.isFinite(cut)) { out.push(t); continue; }
    const late = [];
    while (out.length && out[out.length - 1] && out[out.length - 1].role === 'user' && ms(out[out.length - 1]) > cut) {
      late.unshift(out.pop());
    }
    out.push(t, ...late);
  }
  return out;
}

// An answer to the customer: the bot or a person. A broadcast, an automation or a system message
// is not, and must not make a question look answered.
function isAnswer(t) {
  if (!t || t.role !== 'assistant' || t.isBroadcast) return false;
  return !['automation', 'system', 'broadcast'].includes(t.sentBy || '');
}

const hasText = (x) => x && String(x).trim();

// "Hello?", "Still there?", "??": a nudge to answer, not a question of its own.
const NUDGE_RE = /^(?:(?:hello|helo|hlo|hi+|hey|still\s+there|are\s+you\s+there|r\s+u\s+there|any\s*one\s+there|any\s*body\s+there|koi\s+hai|sir|mam|madam|ji|bhai|हेलो|हैलो|कोई\s+है)[\s?!.,]*)+$/iu;
function isNudge(text) {
  const s = String(text || '').trim();
  return !/[\p{L}\p{N}]/u.test(s) || NUDGE_RE.test(s);
}

// turns: the conversation, oldest first, as built by aiReplySweeper.whatsappHistory
// ({ role, content, text, type, sentBy, isBroadcast, readUpto, at }). Everything after the last answer
// is what the customer is waiting on; the recent part of it is the burst.
// ownAt: when this job's own message arrived, so the burst always includes it.
// isStop(type, text): the STOP detector, so a "msg mat karo" typed after the question is honoured.
function analyzeBurst(turns, { ownAt = null, isStop = null } = {}) {
  const list = inReadingOrder(turns);
  let last = -1;
  for (let i = list.length - 1; i >= 0; i -= 1) {
    if (isAnswer(list[i])) { last = i; break; }
  }
  const unanswered = list.slice(last + 1).filter((t) => t && t.role === 'user');
  const newestAt = unanswered.length ? ms(unanswered[unanswered.length - 1]) : NaN;
  let since = Number.isFinite(newestAt) ? newestAt - BURST_LOOKBACK_MS : -Infinity;
  const ownMs = ownAt ? new Date(ownAt).getTime() : NaN;
  if (Number.isFinite(ownMs)) since = Math.min(since, ownMs - 1000);
  const pending = unanswered.filter((t) => !Number.isFinite(ms(t)) || ms(t) >= since);
  const prev = last >= 0 ? list[last] : null;
  const botAsked = !!(prev && invitesAnswer(prev.content));
  const acks = pending.map((t) => isAckOnly(t.type, t.text));
  // "ok" after the bot asked "Shall I share designs?" is an answer, not a goodbye. A sticker never is.
  const answersBot = botAsked && pending.some((t, i) => acks[i] && !SILENT_TYPES.has(String(t.type || '')));
  // The newest message that says anything about calls decides: "Call me" then "sorry, no call" is no call.
  let contact = null;
  for (let i = pending.length - 1; i >= 0; i -= 1) {
    const s = contactSignal(pending[i].text);
    if (s) { contact = s === 'no_call' ? null : s; break; }
  }
  // A STOP after the question, with nothing but acknowledgements after it.
  let stopped = null;
  if (typeof isStop === 'function') {
    for (let i = unanswered.length - 1; i >= 0; i -= 1) {
      const t = unanswered[i];
      if (isStop(t.type, t.text)) { stopped = t; break; }
      if (!isAckOnly(t.type, t.text)) break;
    }
  }
  const texts = pending.map((t) => t.text).filter(hasText);
  // What the customer actually asked in this burst (acknowledgements and nudges left out), newest
  // last. The lookups use it instead of only the newest message, which may be "ok" or "hello?" after
  // the real question.
  const said = pending.filter((t, i) => !acks[i]).map((t) => t.text).filter(hasText);
  const asked = said.filter((q) => !isNudge(q));
  const questions = asked.length ? asked : said;
  return {
    pending: pending.length,
    alreadyAnswered: unanswered.length === 0,
    ackOnly: pending.length > 0 && acks.every(Boolean) && !answersBot,
    contact,
    stopped,
    texts,
    // The FAQ path answers ONE question verbatim, so it is only taken when there is one.
    questionCount: asked.length,
    latestQuestion: questions.length ? questions[questions.length - 1] : null,
    // Knowledge retrieval may search several.
    queryText: questions.slice(-3).join('\n'),
  };
}

// ---- volume ceiling -------------------------------------------------------------------------------
function effectiveDailyCap(agent) {
  const own = Number(agent && agent.max_replies_per_day) || 40;
  return Math.max(1, Math.min(own, config.ai.maxRepliesPerDayCeiling));
}

// ---- Meta account signals ------------------------------------------------------------------------
// Cloud API error codes that mean the ACCOUNT (not this one customer) is blocked: 368 restricted or
// disabled for a policy violation, 131031 account locked, 131048 spam rate limit on the number,
// 131064 messaging limit for template classification violations (blocks free-form replies too).
const ACCOUNT_BLOCK_CODES = new Set([368, 131031, 131048, 131064]);
function isAccountBlockCode(code) { return ACCOUNT_BLOCK_CODES.has(Number(code)); }

const PAUSE_ACCOUNT_EVENTS = new Set(['ACCOUNT_VIOLATION', 'ACCOUNT_RESTRICTION', 'DISABLED_UPDATE', 'ACCOUNT_DELETED']);
// Meta dropped the Flagged status and quality downgrades in Oct-2025 (the field now carries
// ONBOARDING / THROUGHPUT_UPGRADE). Kept as a guard in case an older payload still arrives.
const PAUSE_QUALITY_EVENTS = new Set(['FLAGGED', 'DOWNGRADE']);

// account_update / phone_number_quality_update changes → [{ field, event, pause, detail, wabaId }].
// wabaId is the entry id (the WhatsApp Business Account). Never throws.
function metaAccountSignals(payload) {
  const out = [];
  const entries = payload && Array.isArray(payload.entry) ? payload.entry : [];
  for (const entry of entries) {
    const changes = entry && Array.isArray(entry.changes) ? entry.changes : [];
    const wabaId = entry && entry.id != null ? String(entry.id) : null;
    for (const ch of changes) {
      const v = (ch && ch.value) || {};
      const event = v.event ? String(v.event).toUpperCase() : null;
      if (ch && ch.field === 'account_update') {
        const ban = v.ban_info && v.ban_info.waba_ban_state;
        const banStates = (Array.isArray(ban) ? ban : [ban]).filter(Boolean).map((s) => String(s).toUpperCase());
        const reinstated = banStates.length > 0 && banStates.every((s) => s === 'REINSTATE');
        const restrictions = Array.isArray(v.restriction_info)
          ? v.restriction_info.map((r) => r && r.restriction_type).filter(Boolean) : [];
        const violation = v.violation_info && v.violation_info.violation_type;
        const detail = [violation && `violation: ${violation}`, restrictions.length && `restrictions: ${restrictions.join(', ')}`,
          banStates.length && `ban: ${banStates.join(', ')}`].filter(Boolean).join('; ') || null;
        out.push({ field: 'account_update', event, pause: !!event && PAUSE_ACCOUNT_EVENTS.has(event) && !reinstated, detail, wabaId });
      } else if (ch && ch.field === 'phone_number_quality_update') {
        const detail = [v.display_phone_number && `number: ${v.display_phone_number}`, v.current_limit && `limit: ${v.current_limit}`]
          .filter(Boolean).join('; ') || null;
        out.push({ field: 'phone_number_quality_update', event, pause: !!event && PAUSE_QUALITY_EVENTS.has(event), detail, wabaId });
      }
    }
  }
  return out;
}

// ---- fixed replies ---------------------------------------------------------------------------------
function callbackText(business) {
  return `Sure! Someone from ${business || 'our team'} will call you shortly on this number.`;
}

function holdingText(agent, business) {
  const own = agent && agent.handoff_message && String(agent.handoff_message).trim();
  return own || `Thanks for your message! Someone from ${business || 'our team'} will get back to you shortly.`;
}

module.exports = {
  isAckOnly,
  asksForDetails,
  countDetailAsks,
  stripDetailAsks,
  hasSubstance,
  detectContactRequest,
  inReadingOrder,
  analyzeBurst,
  effectiveDailyCap,
  isAccountBlockCode,
  metaAccountSignals,
  callbackText,
  holdingText,
  ACCOUNT_BLOCK_CODES,
};
